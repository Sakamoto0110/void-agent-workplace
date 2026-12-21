using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public sealed record Envelope(string Id, string InstallationId, string OperationId, string Kind,
    long SentAt, JsonElement Body, long? ExpiresAt = null, int Version = 1);

internal static class Sql
{
    internal static SqliteConnection Open(string path, bool create)
    {
        var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = path, Pooling = false, ForeignKeys = true,
            Mode = create ? SqliteOpenMode.ReadWriteCreate : SqliteOpenMode.ReadWrite,
            DefaultTimeout = 5
        }.ToString());
        try
        {
            db.Open();
            if (!string.Equals(db.Value("PRAGMA journal_mode=WAL"), "wal", StringComparison.OrdinalIgnoreCase))
                throw new IOException("WAL mode required.");
            db.Exec("PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF;");
            return db;
        }
        catch { db.Dispose(); throw; }
    }

    internal static SqliteCommand Cmd(this SqliteConnection db, string sql, SqliteTransaction? tx = null,
        params object?[] args)
    {
        var cmd = db.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = sql;
        for (int i = 0; i < args.Length; i++) cmd.Parameters.AddWithValue("$p" + i, args[i] ?? DBNull.Value);
        return cmd;
    }

    internal static int Exec(this SqliteConnection db, string sql, SqliteTransaction? tx = null, params object?[] args)
    {
        using var cmd = db.Cmd(sql, tx, args);
        return cmd.ExecuteNonQuery();
    }

    internal static string? Value(this SqliteConnection db, string sql, SqliteTransaction? tx = null, params object?[] args)
    {
        using var cmd = db.Cmd(sql, tx, args);
        return cmd.ExecuteScalar()?.ToString();
    }
}

// The same envelope validator and transaction serve direct writes and every buffer strategy.
public sealed partial class DataStore : IDisposable
{
    private readonly Func<SqliteConnection, IWriteSession> openWriter;
    private readonly IWriteSession writer;
    internal SqliteConnection Db => writer.Db;
    internal readonly string Folder;
    internal readonly string StoreId;
    private readonly string? owner;
    internal string? Owner => owner;
    private readonly TimeProvider clock;
    private long nextRetention;
    private readonly object gate = new();
    private static readonly JsonSerializerOptions Json = new() {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, AllowDuplicateProperties = false,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull, MaxDepth = 16
    };
    internal long Now => clock.GetUtcNow().ToUnixTimeMilliseconds();
    internal object Gate => gate;
    internal void UpdateIndex(Action<IWriteSession, SqliteTransaction> update)
    {
        lock (gate) writer.InTransaction(tx => update(writer, tx));
    }

    public DataStore(string directory, string? installationId = null, TimeProvider? time = null)
        : this(directory, installationId, time, static db => new NekoSession(db)) { }

    internal IWriteSession OpenWriter(string file, bool create)
    {
        var db = Sql.Open(file, create);
        try { return openWriter(db); }
        catch { db.Dispose(); throw; }
    }

    internal DataStore(string directory, string? installationId, TimeProvider? time,
        Func<SqliteConnection, IWriteSession> openWriter)
        : this(directory, installationId, time, openWriter, null, false) { }

    private DataStore(string directory, string? installationId, TimeProvider? time,
        Func<SqliteConnection, IWriteSession> openWriter, InstanceDefinition? definition, bool provision)
    {
        managed = definition;
        this.openWriter = openWriter;
        if (installationId != null) CheckId(installationId);
        owner = installationId;
        clock = time ?? TimeProvider.System;
        Folder = definition == null ? Directory.CreateDirectory(directory).FullName : directory;
        string file = Path.Combine(Folder, "main.sqlite");
        bool create = !File.Exists(file);
        if (managed != null && create != provision)
            throw new InvalidDataException("Use the explicit instance creation script for a new database.");
        if (create && (Directory.Exists(Path.Combine(Folder, "buffers")) ||
            File.Exists(file + "-wal") || File.Exists(file + "-shm")))
            throw new InvalidDataException("Missing primary store. Preserve its buffers for recovery.");
        writer = OpenWriter(file, create);
        try
        {
            using var tx = Db.BeginTransaction();
            if (managed != null)
            {
                if (provision) InitializeManaged(Db, tx, managed);
                StoreId = VerifyIdentity(Db, tx, managed);
                tx.Commit();
                return;
            }
            if (Db.Value("PRAGMA user_version", tx) == "0" && create)
            {
                InitializeV1(Db, tx, owner);
            }
            if (Db.Value("PRAGMA user_version", tx) is not ("1" or "2")) throw new InvalidDataException("Unsupported schema.");
            StoreId = Db.Value("SELECT id FROM store_meta WHERE singleton=1 AND owner IS $p0 AND (SELECT count(*) FROM store_meta)=1", tx, owner)
                ?? throw new InvalidDataException("Wrong store owner.");
            if (!Guid.TryParseExact(StoreId, "N", out _)) throw new InvalidDataException("Invalid store identity.");
            StorageSchema.Upgrade(Db, tx);
            tx.Commit();
        }
        catch { writer.Dispose(); throw; }
    }

    internal static void InitializeV1(SqliteConnection db, SqliteTransaction tx, string? owner)
    {
        InitializeBase(db, tx, owner);
        Domain.Initialize(db, tx);
        Telemetry.Initialize(db, tx);
    }

    private static void InitializeBase(SqliteConnection db, SqliteTransaction tx, string? owner)
    {
        if (db.Value("SELECT count(*) FROM sqlite_master", tx) != "0")
            throw new InvalidDataException("Expected an empty database.");
        db.Exec("""
            CREATE TABLE store_meta(singleton INTEGER PRIMARY KEY CHECK(singleton=1), id TEXT NOT NULL, owner TEXT);
            INSERT INTO store_meta(singleton,id,owner) VALUES(1,$p0,$p1);
            CREATE TABLE ring_config(singleton INTEGER PRIMARY KEY CHECK(singleton=1),
                slots INTEGER NOT NULL, max_items INTEGER NOT NULL, max_bytes INTEGER NOT NULL, max_age INTEGER NOT NULL);
            CREATE TABLE events(id TEXT PRIMARY KEY NOT NULL, installation TEXT NOT NULL, operation TEXT NOT NULL,
                kind TEXT NOT NULL, sent_at INTEGER NOT NULL, digest TEXT NOT NULL,
                outcome TEXT NOT NULL CHECK(outcome IN ('applied','expired')), processed_at INTEGER NOT NULL);
            CREATE TABLE buffer_timeouts(payload TEXT NOT NULL CHECK(json_valid(payload)), cancelled_at INTEGER NOT NULL);
            CREATE UNIQUE INDEX timeout_id ON buffer_timeouts(json_extract(payload,'$.id'));
            CREATE INDEX timeout_age ON buffer_timeouts(cancelled_at);
            PRAGMA user_version=1;
            """, tx, Guid.NewGuid().ToString("N"), owner);
    }

    internal static void CheckId(string id)
    {
        if (string.IsNullOrWhiteSpace(id) || id.Length > 128 || !char.IsAsciiLetterOrDigit(id[0]) ||
            id.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not ('.' or '-' or '_')))
            throw new InvalidDataException("Invalid envelope identifier.");
    }

    internal string Encode(Envelope item)
    {
        CheckId(item.Id);
        CheckId(item.InstallationId);
        CheckId(item.OperationId);
        CheckId(item.Kind);
        if ((item.Version != 1 && !(item.Kind == "log" && item.Version == 2)) ||
            item.SentAt <= 0 || item.ExpiresAt <= item.SentAt ||
            item.Body.ValueKind != JsonValueKind.Object || (owner != null && item.InstallationId != owner))
            throw new InvalidDataException("Invalid envelope or owner.");
        if (item.Kind == "telemetry") Telemetry.Validate(item);
        else Domain.Validate(item);
        if (managed?.Kind == "global") ValidateIndicator(item, managed);
        var payload = JsonSerializer.Serialize(item, Json);
        if (Encoding.UTF8.GetByteCount(payload) > 65536)
            throw new InvalidDataException("Envelope exceeds 64 KiB.");
        using var parsed = JsonDocument.Parse(payload, new JsonDocumentOptions { AllowDuplicateProperties = false });
        return payload;
    }

    internal static Envelope Decode(string payload) =>
        JsonSerializer.Deserialize<Envelope>(payload, Json) ?? throw new InvalidDataException("Empty envelope.");

    public void Write(IReadOnlyList<Envelope> items)
    {
        if (items.Count == 0) return;
        var batch = items.Select(item => (item, payload: Encode(item))).ToArray();
        Commit(batch, []);
    }

    // A newer producer can leave a mixed segment. Preserve unknown versions
    // verbatim. Malformed known data or a foreign owner blocks release instead.
    internal void Deliver(List<string> payloads)
    {
        var known = new List<(Envelope item, string payload)>(payloads.Count);
        var future = new List<(int version, string payload)>();
        foreach (var payload in payloads)
        {
            using var doc = JsonDocument.Parse(payload, new JsonDocumentOptions { AllowDuplicateProperties = false });
            var root = doc.RootElement;
            if (root.TryGetProperty("version", out var field) && field.TryGetInt32(out int version) && version > 2)
            {
                if (managed?.Kind == "global") throw new InvalidDataException("Unknown global event schema.");
                if (!root.TryGetProperty("installationId", out var id) || id.ValueKind != JsonValueKind.String ||
                    (owner != null && id.GetString() != owner) || Encoding.UTF8.GetByteCount(payload) > 65536)
                    throw new InvalidDataException("Invalid quarantined envelope or owner.");
                CheckId(id.GetString()!);
                future.Add((version, payload));
                continue;
            }
            var item = Decode(payload);
            known.Add((item, Encode(item)));
        }
        Commit(known, future);
    }

    private static string Digest(string payload) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(payload)));

    private void Commit(IReadOnlyList<(Envelope item, string payload)> batch,
        IReadOnlyList<(int version, string payload)> future)
    {
        lock (gate)
        {
            long now = Now;
            writer.InTransaction(tx =>
            {
                Apply(batch, tx, now);
                foreach (var (version, payload) in future)
                    writer.Insert("""
                        INSERT INTO quarantined_envelopes(digest,payload,received_at,version)
                        VALUES($digest,$raw,$now,$version) ON CONFLICT(digest) DO NOTHING
                        """, new() { ["$digest"] = Digest(payload), ["$raw"] = payload, ["$now"] = now, ["$version"] = version });
                if (now >= nextRetention) ExpireDetails(now);
            });
            if (now >= nextRetention) nextRetention = now + 86_400_000;
        }
    }

    // Keep the durable identity and final outcome in events for replay safety.
    private void ExpireDetails(long now)
    {
        writer.Delete("DELETE FROM buffer_timeouts WHERE cancelled_at < $cutoff",
            new() { ["$cutoff"] = now - 7 * 86_400_000L });
        writer.Delete("""
            DELETE FROM logs WHERE event_id IN
                (SELECT id FROM events WHERE kind='log' AND processed_at < $cutoff)
            """, new() { ["$cutoff"] = now - 30 * 86_400_000L });
    }

    private void Apply(IReadOnlyList<(Envelope item, string payload)> batch, SqliteTransaction tx, long now)
    {
        foreach (var (item, payload) in batch)
        {
            var digest = Digest(payload);
            bool expired = item.ExpiresAt <= now;
            int rows = writer.Insert("""
                INSERT INTO events(id,installation,operation,kind,sent_at,digest,outcome,processed_at)
                VALUES($id,$installation,$operation,$kind,$sent,$digest,$outcome,$now)
                ON CONFLICT(id) DO NOTHING
                """, new()
            {
                ["$id"] = item.Id, ["$installation"] = item.InstallationId, ["$operation"] = item.OperationId,
                ["$kind"] = item.Kind, ["$sent"] = item.SentAt, ["$digest"] = digest,
                ["$outcome"] = expired ? "expired" : "applied", ["$now"] = now
            });
            if (rows == 0)
            {
                if (Db.Value("SELECT digest FROM events WHERE id=$p0", tx, item.Id) != digest)
                    throw new InvalidDataException("Event ID reused with different content.");
                continue;
            }
            if (expired)
                writer.Insert("INSERT INTO buffer_timeouts(payload,cancelled_at) VALUES($payload,$now)",
                    new() { ["$payload"] = payload, ["$now"] = now });
            else if (item.Kind == "telemetry") Telemetry.Project(writer, tx, item);
            else Domain.Project(writer, item);
        }
    }

    public long Count() { lock (gate) return long.Parse(Db.Value("SELECT count(*) FROM events")!); }
    public string[] EventIds()
    {
        lock (gate)
        {
            using var cmd = Db.Cmd("SELECT id FROM events ORDER BY id");
            using var reader = cmd.ExecuteReader();
            var ids = new List<string>();
            while (reader.Read()) ids.Add(reader.GetString(0));
            return ids.ToArray();
        }
    }
    public void Dispose() => writer.Dispose();
}
