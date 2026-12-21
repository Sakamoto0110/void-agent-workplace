using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

/// <summary>
/// Full cold copies for the Windows data lab. Use dedicated, trusted local
/// directories. Close every reader and writer first. Resolve leftover SQLite
/// sidecars through the owning store before capture. Hashes detect damage,
/// they do not authenticate the author of a backup.
/// </summary>
public static class Recovery
{
    private const string Type = "vaw.data.recovery/1";
    private const string ManifestFile = "manifest.json";
    private sealed record Database(int SchemaVersion, string Sha256);
    private sealed record Store(string Scope, string StoreId, Database Main, Database[] Buffers);
    private sealed record Manifest(string Type, DateTimeOffset CapturedAt, string SourceRevision,
        bool Complete, string[] Omissions, Store[] Stores);
    private sealed record Source(string Scope, string Folder, FileStream Main, FileStream[] Buffers);
    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, WriteIndented = true,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow, AllowDuplicateProperties = false,
        RespectRequiredConstructorParameters = true, RespectNullableAnnotations = true
    };

    /// <summary>
    /// Map "global" and/or installation IDs to absolute store directories.
    /// Supply a 7–64 digit hexadecimal source revision. The destination must
    /// be a new, absolute path with an existing parent.
    /// </summary>
    public static void Backup(IReadOnlyDictionary<string, string> stores, string destination, string revision) =>
        Backup(stores, destination, revision, null);

    internal static void Backup(IReadOnlyDictionary<string, string> stores, string destination, string revision,
        Action? beforeManifest)
    {
        if (!Revision(revision)) throw new InvalidDataException("Expected a source commit revision.");
        destination = RecoveryFiles.Folder(destination, true);
        using var held = new RecoveryFiles();
        var sources = Freeze(stores, destination, held);
        var captured = DateTimeOffset.UtcNow;
        RecoveryFiles.Publish(destination, stage =>
        {
            var copies = CopyAll(sources, stage);
            beforeManifest?.Invoke();
            var manifest = new Manifest(Type, captured, revision, true, [], copies);
            using var file = new FileStream(Path.Combine(stage, ManifestFile), FileMode.CreateNew, FileAccess.Write);
            JsonSerializer.Serialize(file, manifest, Json);
            file.Flush(true);
        });
    }

    /// <summary>
    /// Restore every scope into a new directory as &lt;destination&gt;/&lt;scope&gt;/main.sqlite
    /// and, where provisioned, buffers/b1.sqlite through buffers/bN.sqlite.
    /// No registration, upgrade, queue drain or replacement of live data occurs.
    /// </summary>
    public static void Restore(string backup, string destination)
    {
        backup = RecoveryFiles.Folder(backup);
        destination = RecoveryFiles.Folder(destination, true);
        RecoveryFiles.Outside(backup, destination);
        using var held = new RecoveryFiles();
        var manifest = JsonSerializer.Deserialize<Manifest>(held.Hold(Path.Combine(backup, ManifestFile)), Json);
        if (manifest is not { Type: Type, Complete: true, Omissions.Length: 0, Stores.Length: > 0 } ||
            manifest.CapturedAt == default || manifest.CapturedAt.Offset != TimeSpan.Zero ||
            !Revision(manifest.SourceRevision) || manifest.Stores.Any(s => s is null))
            throw new InvalidDataException("A complete recovery backup is required.");
        var stores = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in manifest.Stores)
        {
            CheckScope(entry.Scope);
            if (!stores.TryAdd(entry.Scope, Path.Combine(backup, entry.Scope)))
                throw new InvalidDataException("Duplicate recovery scope.");
        }
        RecoveryFiles.ExactEntries(backup, stores.Keys.Append(ManifestFile));
        var sources = Freeze(stores, destination, held);
        RecoveryFiles.Publish(destination, stage =>
        {
            var copies = CopyAll(sources, stage);
            foreach (var (copy, expected) in copies.Zip(manifest.Stores))
                if (copy.Scope != expected.Scope || copy.StoreId != expected.StoreId ||
                    copy.Main != expected.Main || !copy.Buffers.SequenceEqual(expected.Buffers))
                    throw new InvalidDataException("Backup identity, schema, inventory or SHA-256 mismatch.");
        });
    }

    private static bool Revision(string revision) =>
        revision is { Length: >= 7 and <= 64 } && revision.All(char.IsAsciiHexDigit);

    private static void CheckScope(string scope)
    {
        DataStore.CheckId(scope);
        RecoveryFiles.CheckName(scope);
        if (scope.Equals(ManifestFile, StringComparison.OrdinalIgnoreCase) ||
            (scope != "global" && scope.Equals("global", StringComparison.OrdinalIgnoreCase)))
            throw new InvalidDataException("Reserved scope name.");
    }

    private static string Slot(int index) => $"b{index + 1}.sqlite";

    private static int Inventory(string folder)
    {
        var buffers = Path.Combine(folder, "buffers");
        if (!Directory.Exists(buffers))
        {
            RecoveryFiles.ExactEntries(folder, ["main.sqlite"]);
            return 0;
        }
        RecoveryFiles.ExactEntries(folder, ["main.sqlite", "buffers"]);
        RecoveryFiles.Folder(buffers);
        int count = Directory.EnumerateFileSystemEntries(buffers).Count();
        if (count is < 1 or > 32) throw new InvalidDataException("Invalid number of buffers.");
        RecoveryFiles.ExactEntries(buffers, Enumerable.Range(0, count).Select(Slot));
        return count;
    }

    private static Source[] Freeze(IReadOnlyDictionary<string, string> stores, string destination, RecoveryFiles held)
    {
        var scopes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var sources = new List<Source>();
        foreach (var (scope, directory) in stores)
        {
            CheckScope(scope);
            if (!scopes.Add(scope)) throw new InvalidDataException("Duplicate recovery scope.");
            string folder = RecoveryFiles.Folder(directory);
            RecoveryFiles.Outside(folder, destination);
            var main = held.Hold(Path.Combine(folder, "main.sqlite"));
            var buffers = Enumerable.Range(0, Inventory(folder))
                .Select(i => held.Hold(Path.Combine(folder, "buffers", Slot(i)))).ToArray();
            sources.Add(new(scope, folder, main, buffers));
        }
        if (sources.Count == 0) throw new InvalidDataException("Select at least one store.");
        // All selected files are now locked together. Recheck for sidecars or
        // a layout change during acquisition before reading the first byte.
        foreach (var source in sources)
            if (Inventory(source.Folder) != source.Buffers.Length)
                throw new IOException("Store layout changed during capture.");
        return sources.ToArray();
    }

    private static Store[] CopyAll(Source[] sources, string stage)
    {
        var copies = sources.Select(source => CopyStore(source, Path.Combine(stage, source.Scope))).ToArray();
        if (copies.Select(s => s.StoreId).Distinct(StringComparer.OrdinalIgnoreCase).Count() != copies.Length)
            throw new InvalidDataException("Duplicate store identity.");
        return copies;
    }

    private static Store CopyStore(Source source, string folder)
    {
        Directory.CreateDirectory(folder);
        string? owner = source.Scope == "global" ? null : source.Scope;
        string id = "";
        int count = source.Buffers.Length;
        int maxItems = 0, maxBytes = 0;
        var main = Copy(source.Main, Path.Combine(folder, "main.sqlite"), (db, schema) =>
        {
            StorageSchema.Verify(db, null, schema);
            id = db.Value("""
                SELECT id FROM store_meta WHERE singleton=1 AND owner IS $p0
                  AND (SELECT count(*) FROM store_meta)=1
                  AND NOT EXISTS(SELECT 1 FROM events WHERE $p0 IS NOT NULL AND installation IS NOT $p0)
                """, null, owner) ?? throw new InvalidDataException("Unexpected store owner.");
            if (!Guid.TryParseExact(id, "N", out _)) throw new InvalidDataException("Invalid store identity.");
            using var query = db.Cmd("SELECT singleton, slots, max_items, max_bytes, max_age FROM ring_config");
            using var row = query.ExecuteReader();
            if (row.Read())
            {
                maxItems = row.GetInt32(2);
                maxBytes = row.GetInt32(3);
                if (row.GetInt64(0) != 1 || count == 0 || row.GetInt64(1) != count ||
                    maxItems <= 0 || maxBytes <= 0 || row.GetInt64(4) <= 0 || row.Read())
                    throw new InvalidDataException("Incorrect buffer inventory or settings.");
            }
            else if (count != 0) throw new InvalidDataException("Unexpected buffers on a direct store.");
        });
        var buffers = new Database[count];
        var generations = new List<WriteRing.Generation>();
        string directory = Path.Combine(folder, "buffers");
        if (count > 0) Directory.CreateDirectory(directory);
        for (int i = 0; i < count; i++)
        {
            buffers[i] = Copy(source.Buffers[i], Path.Combine(directory, Slot(i)), (db, schema) =>
            {
                if (schema != 1) throw new InvalidDataException("Unsupported buffer schema.");
                generations.Add(WriteRing.Inspect(db, null, id, i, count, maxItems, maxBytes, owner));
            });
        }
        WriteRing.CheckOrder(generations, count);
        return new(source.Scope, id, main, buffers);
    }

    // Verify SQLite on an exact immutable copy. Opening the originals in
    // SQLite would require dropping the snapshot locks and might create WALs.
    private static Database Copy(FileStream source, string path, Action<SqliteConnection, int> inspect)
    {
        using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write))
        {
            source.CopyTo(output);
            output.Flush(true);
        }
        source.Position = 0;
        var hash = SHA256.HashData(source);
        using (var file = File.OpenRead(path))
            if (!SHA256.HashData(file).SequenceEqual(hash)) throw new IOException("Incomplete database copy.");
        using var db = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = new Uri(path).AbsoluteUri + "?immutable=1", Mode = SqliteOpenMode.ReadOnly, Pooling = false
        }.ToString());
        db.Open();
        db.Exec("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;");
        if (db.Value("PRAGMA integrity_check") != "ok" || db.Value("PRAGMA foreign_key_check") != null)
            throw new InvalidDataException("Database integrity check failed.");
        int schema = int.Parse(db.Value("PRAGMA user_version")!);
        inspect(db, schema);
        return new(schema, Convert.ToHexString(hash));
    }
}
