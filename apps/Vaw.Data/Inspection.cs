using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

// A fresh projection of committed history. It has no recovery metadata or write queue.
public static class Inspection
{
    private const string Type = "vaw.data.inspection/1";
    private const string MetadataSchema = "CREATE TABLE inspection_metadata(manifest_hash TEXT NOT NULL) STRICT";
    private static readonly JsonSerializerOptions Json = new() {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, WriteIndented = true,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow, AllowDuplicateProperties = false,
        RespectRequiredConstructorParameters = true, RespectNullableAnnotations = true
    };
    private static readonly JsonSerializerOptions Compact = new(Json) { WriteIndented = false };
    private sealed record Source(string Owner, int SchemaVersion, DateTimeOffset CapturedAt, long Rows);
    private sealed record Manifest(string Type, int SchemaVersion, string SourceRevision, DateTimeOffset CapturedAt,
        bool Complete, bool Anonymized, string TimeBasis, string[] Fields, string[] Omissions,
        Source[] Sources, long Rows, string Sha256);

    private static readonly string[] Usage = [
        "tokens", "input_tokens", "cached_input_tokens", "output_tokens", "observations"
    ];
    private static readonly string[] Numbers = [
        "sent_at", "processed_at", "duration_ms", "observed", .. Usage, "attempt", "elapsed_ms"
    ];
    private static readonly string[] Allowed = [
        "owner", "installation", "operation", "id", "kind", "outcome", "severity", "code", "level", "sample",
        "turn", "source", "status", "retry_of", "request", "parent", "revision", .. Numbers
    ];

    private const string AdditionalRevisions = """
        LEFT JOIN operation_sources o ON e.kind='operation' AND o.installation=e.installation AND o.event_id=e.id
        LEFT JOIN validation_timeline v ON e.kind IN ('observation','decision')
            AND v.installation=e.installation AND v.event_id=e.id
        """;

    // The ledger includes superseded measurement events. Only rows with a non-null
    // level contribute to the current projection, just as in the source telemetry table.
    private static string Select(bool version2) => $$"""
        SELECT $owner AS owner, e.installation, e.operation, e.id, e.kind, e.sent_at, e.processed_at,
               e.outcome, l.severity, l.code, l.duration_ms, t.observed, t.level, t.sample, t.turn,
               t.source, t.tokens, t.input_tokens, t.cached_input_tokens, t.output_tokens, t.observations,
               t.status, t.retry_of, t.attempt, t.request, t.parent, t.elapsed_ms,
               coalesce(t.revision,p.revision,a.revision,c.revision{{(version2 ? ",o.revision,v.revision" : "")}}) AS revision
        FROM events e
        LEFT JOIN logs l ON e.kind='log' AND l.event_id=e.id
        LEFT JOIN telemetry t ON e.kind='telemetry' AND t.installation=e.installation
            AND t.operation=e.operation AND t.event_id=e.id
        LEFT JOIN projects p ON e.kind='project' AND p.installation=e.installation AND p.event_id=e.id
        LEFT JOIN validation_attempts a ON e.kind='attempt' AND a.installation=e.installation AND a.event_id=e.id
        LEFT JOIN catalog_observations c ON e.kind='catalog' AND c.installation=e.installation AND c.event_id=e.id
        {{(version2 ? AdditionalRevisions : "")}}
        WHERE e.installation COLLATE BINARY = $installation
        """;

    /// <summary>
    /// Export the selected installation IDs from the global store and their own stores.
    /// Each source has an independent committed snapshot. A missing source aborts the export.
    /// Anonymization preserves equality within this one export. Counts and intervals remain visible.
    /// </summary>
    public static void Export(IReadOnlyDictionary<string, string> stores, IReadOnlyCollection<string> installations,
        IReadOnlyCollection<string> fields, string destination, string revision, bool anonymize) =>
        Export(stores, installations, fields, destination, revision, anonymize, null);

    internal static void Export(IReadOnlyDictionary<string, string> stores, IReadOnlyCollection<string> installations,
        IReadOnlyCollection<string> fields, string destination, string revision, bool anonymize, Action? afterRow)
    {
        string[] scopes = [.. installations], columns = [.. fields];
        foreach (var scope in scopes) DataStore.CheckId(scope);
        if (scopes.Length == 0 || scopes.Distinct(StringComparer.OrdinalIgnoreCase).Count() != scopes.Length ||
            scopes.Contains("global", StringComparer.OrdinalIgnoreCase))
            throw new InvalidDataException("Choose distinct installation IDs.");
        if (!Revision(revision))
            throw new InvalidDataException("Expected a source commit revision.");
        string schema = Schema(columns);
        var paths = new Dictionary<string, string>(stores, StringComparer.Ordinal);
        string target = RecoveryFiles.Folder(Path.GetFullPath(destination), true);
        foreach (string path in paths.Values) CheckDestination(path, target);
        foreach (string key in scopes.Prepend("global"))
        {
            if (!paths.TryGetValue(key, out var path) || !File.Exists(Path.Combine(path, "main.sqlite")))
                throw new InvalidDataException($"Unavailable inspection source: {key}.");
            CheckFile(Path.Combine(path, "main.sqlite"));
        }
        string stage = Path.Combine(Path.GetDirectoryName(target)!, ".partial-" + Guid.NewGuid().ToString("N"));
        string file = Path.Combine(stage, "inspect.sqlite");
        var projection = new Projection(anonymize);
        var sources = new List<Source>();
        Directory.CreateDirectory(stage);
        try
        {
            Manifest manifest;
            using (var db = Open(file, true))
            using (var tx = db.BeginTransaction())
            {
                db.Exec(schema + "; " + MetadataSchema + "; PRAGMA user_version=1;", tx);
                var names = string.Join(',', columns.Select(c => $"\"{c}\""));
                var parameters = string.Join(',', columns.Select(c => "$" + c));
                using var write = db.Cmd($"INSERT INTO history({names}) VALUES({parameters})", tx);
                foreach (var name in columns)
                    write.Parameters.Add("$" + name, Numbers.Contains(name) ? SqliteType.Integer : SqliteType.Text);
                foreach (string key in scopes.Prepend("global"))
                    sources.Add(Copy(paths[key], key, scopes, columns, projection, write, afterRow));
                manifest = new Manifest(Type, 1, revision, DateTimeOffset.UtcNow, true, anonymize, TimeBasis(anonymize),
                    columns, Omissions(columns), [.. sources], sources.Sum(s => s.Rows), "");
                db.Exec("INSERT INTO inspection_metadata(manifest_hash) VALUES($p0)", tx, MetadataDigest(manifest));
                tx.Commit();
            }
            manifest = manifest with { Sha256 = Digest(file) };
            File.WriteAllText(Path.Combine(stage, "manifest.json"), JsonSerializer.Serialize(manifest, Json));
            Verify(stage);
            Directory.Move(stage, target);
        }
        catch
        {
            File.Delete(file + "-journal");
            File.Delete(file);
            File.Delete(Path.Combine(stage, "manifest.json"));
            Directory.Delete(stage);
            throw;
        }
    }

    // Excluded stores may be offline. Validate their declared names and every
    // existing ancestor without creating any part of a missing store.
    private static void CheckDestination(string path, string target)
    {
        if (!Path.IsPathFullyQualified(path)) throw new InvalidDataException("Expected an absolute store path.");
        string source = Path.TrimEndingDirectorySeparator(path.Replace('/', Path.DirectorySeparatorChar));
        if (source.Equals(target, StringComparison.OrdinalIgnoreCase))
            throw new IOException("A store path cannot be an inspection destination.");
        RecoveryFiles.Outside(source, target);
        string candidate = source;
        while (!Path.Exists(candidate) && !Path.Exists(Path.GetDirectoryName(candidate)))
        {
            RecoveryFiles.CheckName(Path.GetFileName(candidate));
            candidate = Path.GetDirectoryName(candidate) ?? throw new IOException("Missing store root.");
        }
        RecoveryFiles.Folder(candidate, !Path.Exists(candidate));
    }

    private static void CheckFile(string path)
    {
        if ((File.GetAttributes(path) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0)
            throw new IOException("Inspection requires ordinary files.");
    }

    // SQLite can create WAL sidecars even on a read-only open. Use immutable
    // mode only while Windows excludes writers and no sidecar needs replay.
    internal static FileStream? HoldColdFile(string file)
    {
        FileStream held;
        try { held = File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read); }
        catch (IOException e) when (e.HResult == unchecked((int)0x80070020)) { return null; } // Sharing violation.
        if (!Path.Exists(file + "-wal") && !Path.Exists(file + "-shm") && !Path.Exists(file + "-journal"))
            return held;
        held.Dispose();
        return null;
    }

    private static Source Copy(string path, string key, string[] scopes, string[] columns, Projection projection,
        SqliteCommand write, Action? afterRow)
    {
        string file = Path.Combine(path, "main.sqlite");
        using var held = HoldColdFile(file);
        using var db = Open(held == null ? file : new Uri(file).AbsoluteUri + "?immutable=1", false);
        using var snapshot = db.BeginTransaction(deferred: true);
        string? version = db.Value("PRAGMA user_version", snapshot);
        var captured = DateTimeOffset.UtcNow;
        bool global = key == "global";
        if (version is not ("1" or "2") || db.Value("PRAGMA quick_check", snapshot) != "ok" ||
            db.Value("SELECT count(*) FROM store_meta", snapshot) != "1" ||
            !Guid.TryParseExact(db.Value("SELECT id FROM store_meta WHERE singleton=1 AND owner IS $p0",
                snapshot, global ? null : key), "N", out _))
            throw new InvalidDataException($"Invalid inspection source: {key}.");

        using var read = db.Cmd(Select(version == "2"), snapshot);
        read.Parameters.AddWithValue("$owner", global ? "global" : "local");
        var scope = read.Parameters.Add("$installation", SqliteType.Text);
        long rows = 0;
        foreach (string installation in global ? scopes : [key])
        {
            scope.Value = installation;
            long events = 0, measurements = 0;
            using (var reader = read.ExecuteReader())
            {
                while (reader.Read())
                {
                    for (int i = 0; i < columns.Length; i++)
                        write.Parameters[i].Value = projection.Read(reader, columns[i]);
                    events += write.ExecuteNonQuery();
                    if (reader["level"] is not DBNull) measurements++;
                    afterRow?.Invoke();
                }
            }
            // A mismatched event reference must not silently drop or multiply measurements.
            if (db.Value("""
                SELECT (SELECT count(*) FROM events WHERE installation=$p0)=$p1
                   AND (SELECT count(*) FROM telemetry WHERE installation=$p0)=$p2
                """, snapshot, installation, events, measurements) != "1")
                throw new InvalidDataException("Inspection counts disagree with the source.");
            rows += events;
        }
        snapshot.Commit();
        return new Source(global ? "global" : projection.Scope(key, columns.Contains("installation")),
            int.Parse(version), captured, rows);
    }

    private static string Schema(string[] columns)
    {
        if (columns.Length == 0 || columns.Distinct().Count() != columns.Length || columns.Except(Allowed).Any())
            throw new InvalidDataException("Choose distinct approved inspection fields.");
        if (columns.Intersect(Usage).Any() && (!columns.Contains("level") || !columns.Contains("source")))
            throw new InvalidDataException("Usage counters require both level and source.");
        var definitions = columns.Select(c => $"\"{c}\" " + (Numbers.Contains(c) ? "INTEGER" : "TEXT"));
        return "CREATE TABLE history(" + string.Join(',', definitions) + ") STRICT";
    }

    private static SqliteConnection Open(string file, bool create)
    {
        var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = file, Mode = create ? SqliteOpenMode.ReadWriteCreate : SqliteOpenMode.ReadOnly,
            Pooling = false, DefaultTimeout = 2
        }.ToString());
        try
        {
            db.Open();
            db.Exec("PRAGMA trusted_schema=OFF;");
            return db;
        }
        catch { db.Dispose(); throw; }
    }

    private static string Digest(string file)
    {
        using var input = File.OpenRead(file);
        return Convert.ToHexString(SHA256.HashData(input));
    }

    // Use a fixed property order and compact JSON. The file digest must be
    // blank here because the database itself carries this metadata digest.
    private static string MetadataDigest(Manifest manifest) => Convert.ToHexString(
        SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(manifest with { Sha256 = "" }, Compact)));

    private static string TimeBasis(bool anonymized) =>
        anonymized ? "Milliseconds relative to first selected timestamp" : "Unix milliseconds";

    private static string[] Omissions(string[] fields) => [
        "Other installations, uncommitted changes, buffers, quarantines, timeout payloads and recovery state",
        "Digests, paths, conversation content, log components and domain details beyond revision",
        "Superseded measurement values, free-text methods, gap explanations, tokenizers, client and model",
        .. Allowed.Except(fields)
    ];

    private static bool Revision(string revision) =>
        revision.Length is >= 7 and <= 64 && revision.All(char.IsAsciiHexDigit);

    // The digest checks accidental damage against the supplied manifest. It does not sign the export.
    public static void Verify(string directory)
    {
        directory = RecoveryFiles.Folder(Path.GetFullPath(directory));
        string file = Path.Combine(directory, "inspect.sqlite");
        string metadata = Path.Combine(directory, "manifest.json");
        RecoveryFiles.ExactEntries(directory, ["inspect.sqlite", "manifest.json"]);
        CheckFile(file);
        CheckFile(metadata);
        var manifest = JsonSerializer.Deserialize<Manifest>(File.ReadAllText(metadata), Json);
        if (manifest is not { Type: Type, Complete: true, SchemaVersion: 1, Fields.Length: > 0,
                Sources.Length: > 1, Omissions.Length: > 0 } ||
            !Revision(manifest.SourceRevision) || manifest.CapturedAt == default || manifest.Sources[0]?.Owner != "global" ||
            manifest.TimeBasis != TimeBasis(manifest.Anonymized) || !manifest.Omissions.SequenceEqual(Omissions(manifest.Fields)) ||
            manifest.Sources.Any(s => s is null || s.Rows < 0 || s.SchemaVersion is not (1 or 2) || s.CapturedAt == default) ||
            manifest.Sources.DistinctBy(s => s.Owner).Count() != manifest.Sources.Length ||
            manifest.Rows != manifest.Sources.Sum(s => s.Rows) || manifest.Sha256 != Digest(file))
            throw new InvalidDataException("Invalid inspection manifest or damaged database.");
        using var db = Open(file, false);
        if (db.Value("PRAGMA user_version") != "1" || db.Value("PRAGMA integrity_check") != "ok" ||
            db.Value("SELECT count(*) FROM sqlite_schema") != "2" ||
            db.Value("SELECT sql FROM sqlite_schema WHERE name='inspection_metadata'") != MetadataSchema ||
            db.Value("SELECT count(*) FROM inspection_metadata") != "1" ||
            db.Value("SELECT manifest_hash FROM inspection_metadata") != MetadataDigest(manifest) ||
            db.Value("SELECT sql FROM sqlite_schema WHERE name='history'") != Schema(manifest.Fields) ||
            db.Value("SELECT count(*) FROM history") != manifest.Rows.ToString())
            throw new InvalidDataException("Inspection verification failed.");
    }

    private sealed class Projection(bool anonymize)
    {
        private readonly Dictionary<(string Domain, string Id), string> aliases = [];
        private long? origin;

        private string Alias(string domain, string id)
        {
            if (!aliases.TryGetValue((domain, id), out string? alias))
                aliases[(domain, id)] = alias = Guid.NewGuid().ToString("N");
            return alias;
        }

        public string Scope(string id, bool selected) => anonymize || !selected ? Alias("installation", id) : id;

        public object Read(SqliteDataReader row, string column)
        {
            object value = row[column];
            if (value is DBNull) return value;
            if (Numbers.Contains(column))
            {
                if (value is not long number || number < 0) throw new InvalidDataException("Invalid inspection counter.");
                return anonymize && column is "sent_at" or "processed_at" or "observed"
                    ? number - (origin ??= number) : number;
            }
            if (value is not string text) throw new InvalidDataException("Invalid inspection field.");
            bool valid = column switch
            {
                "owner" => text is "global" or "local",
                "kind" => text is "log" or "project" or "bridge" or "definition" or "plan" or "attempt" or "catalog"
                    or "telemetry" or "observation" or "decision" or "operation",
                "outcome" => text is "applied" or "expired",
                "severity" => text is "trace" or "debug" or "info" or "warn" or "error" or "fatal",
                "level" => text is "run" or "turn" or "request" or "step",
                "source" => text is "Counted" or "Reported" or "Estimated" or "Unavailable",
                "status" => text is "Partial" or "Complete" or "Unavailable" or "Succeeded" or "Failed" or "Interrupted" or "Skipped",
                "turn" when text == "" => true,
                "sample" when row["level"] is "run" => text is "original" or "prepared" or "output",
                "sample" when row["level"] is not ("turn" or "request" or "step") => false,
                _ => Regex.IsMatch(text, @"\A[A-Za-z0-9._-]{1,128}\z")
            };
            if (!valid) throw new InvalidDataException("Invalid inspection metadata.");
            if (!anonymize) return text;
            string installation = (string)row["installation"];
            string run = installation + "/" + row["operation"];
            string turn = run + "/" + row["turn"];
            return column switch
            {
                "installation" => Scope(text, true),
                "operation" => Alias("operation/" + installation, text),
                "id" => Alias("event/" + installation, text),
                "code" => Alias("code", text),
                "revision" => Alias("revision", text),
                "turn" when text != "" => Alias("turn/" + run, text),
                "sample" when row["level"] is "turn" => Alias("turn/" + run, text),
                "sample" when row["level"] is "request" => Alias("request/" + turn, text),
                "sample" when row["level"] is "step" => Alias("step/" + turn, text),
                "retry_of" or "request" => Alias("request/" + turn, text),
                "parent" => Alias("step/" + turn, text),
                _ => text
            };
        }
    }
}
