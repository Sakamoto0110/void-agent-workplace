using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public sealed record LabView(string Scope, string Tab, string Filter, string Path, int Schema,
    DateTimeOffset Observed, string Retention, string[] Columns, string[][] Rows, string[] Sensitive, string Notice);

// A browser never constructs DataStore. Opening that writer could initialize, migrate
// or run retention on the source that the operator intended only to inspect.
public sealed partial class LabBrowser(string root)
{
    public string[] Scopes => ["global", "team", "standalone"];

    private static partial LabView Documents(string root, string scope, string filter, CancellationToken token);

    // Keep the exact projection apart from the mutable arrays used by the grid.
    // Discard it when the UI releases the view. A record copy has no export authority.
    private readonly ConditionalWeakTable<LabView, LabView> snapshots = new();

    public Task<LabView> ReadAsync(string scope, string tab, string filter, CancellationToken token) =>
        Task.Run(() =>
        {
            if (!Scopes.Contains(scope)) throw new ArgumentException("Unknown laboratory scope.");
            try
            {
                string lab = VerifyLab(root);
                token.ThrowIfCancellationRequested();
                var snapshot = tab == "Documents" ? Documents(lab, scope, filter, token)
                    : ReadStore(lab, scope, tab, filter, token);
                var view = snapshot with {
                    Columns = [.. snapshot.Columns], Sensitive = [.. snapshot.Sensitive],
                    Rows = snapshot.Rows.Select(row => row.ToArray()).ToArray()
                };
                token.ThrowIfCancellationRequested();
                snapshots.Add(view, snapshot);
                return view;
            }
            catch (SqliteException ex) when (token.IsCancellationRequested)
            {
                throw new OperationCanceledException("Read cancelled.", ex, token);
            }
            catch (Exception ex) when (ex is SqliteException { SqliteErrorCode: 5 or 6 } ||
                ex is IOException { HResult: unchecked((int)0x80070020) or unchecked((int)0x80070021) })
            {
                throw new IOException($"The {scope} store is locked. Retry after the lock is released.", ex);
            }
            catch (Exception ex) when (ex is SqliteException or UnauthorizedAccessException or IOException)
            {
                throw new IOException($"The {scope} store is unavailable or unreadable. {ex.Message}", ex);
            }
        }, token);

    private static void OrdinaryFile(string file)
    {
        if ((File.GetAttributes(file) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new InvalidDataException("Only ordinary laboratory files are supported.");
    }

    private static string VerifyLab(string root)
    {
        string folder = RecoveryFiles.Folder(root);
        string marker = Path.Combine(folder, "vaw-data-lab.json");
        OrdinaryFile(marker);
        using var input = File.OpenRead(marker);
        using var json = JsonDocument.Parse(input, new JsonDocumentOptions { AllowDuplicateProperties = false });
        var data = json.RootElement;
        if (data.ValueKind != JsonValueKind.Object || !data.TryGetProperty("version", out var version) ||
            version.ValueKind != JsonValueKind.Number || !version.TryGetInt32(out var value) || value != 1 ||
            !data.TryGetProperty("isolated", out var isolated) || isolated.ValueKind != JsonValueKind.True)
            throw new InvalidDataException("Select an isolated VAW data laboratory.");
        return folder;
    }

    private static T WithSnapshot<T>(string root, string scope, CancellationToken token,
        Func<SqliteConnection, SqliteTransaction, string, int, DateTimeOffset, T> read)
    {
        string? owner = scope == "global" ? null : scope;
        string basePath = owner == null ? root : Path.Combine(root, owner, ".governance");
        string file = Path.Combine(RecoveryFiles.Folder(Path.Combine(basePath, "databases")), "main.sqlite");
        OrdinaryFile(file);
        foreach (string suffix in new[] { "-wal", "-shm", "-journal" })
            if (Path.Exists(file + suffix)) OrdinaryFile(file + suffix);

        using var held = Inspection.HoldColdFile(file);
        // Distinguish an exclusive OS lock from a missing or corrupt SQLite file.
        using var shared = held == null ? File.Open(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite) : null;
        using var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = held == null ? file : new Uri(file).AbsoluteUri + "?immutable=1",
            Mode = SqliteOpenMode.ReadOnly, Pooling = false, DefaultTimeout = 1
        }.ToString());
        db.Open();
        using var cancel = token.Register(() => SQLitePCL.raw.sqlite3_interrupt(db.Handle!));
        token.ThrowIfCancellationRequested();
        db.Exec("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;");
        using var tx = db.BeginTransaction(deferred: true);
        int schema = db.Value("PRAGMA user_version", tx) switch {
            "1" => 1, "2" => 2, _ => throw new InvalidDataException("Unsupported laboratory schema.")
        };
        var observed = DateTimeOffset.UtcNow;
        if (db.Value("PRAGMA quick_check", tx) != "ok" || db.Value("PRAGMA foreign_key_check", tx) != null ||
            db.Value("SELECT count(*) FROM store_meta", tx) != "1" ||
            !Guid.TryParseExact(db.Value("SELECT id FROM store_meta WHERE singleton=1 AND owner IS $p0",
                tx, owner), "N", out _) ||
            (owner != null && db.Value("SELECT 1 FROM events WHERE installation IS NOT $p0 LIMIT 1", tx, owner) != null))
            throw new InvalidDataException($"The {scope} store failed ownership or integrity checks.");
        StorageSchema.Verify(db, tx, schema);
        token.ThrowIfCancellationRequested();
        return read(db, tx, file, schema, observed);
    }

    private static LabView ReadStore(string root, string scope, string tab, string filter, CancellationToken token) =>
        WithSnapshot<LabView>(root, scope, token, (db, tx, file, schema, observed) =>
        {
            // Telemetry has no event foreign key. Reject a broken relationship
            // instead of silently displaying a reading missing from T05 history.
            if (tab == "Usage" && db.Value("""
                SELECT 1 FROM telemetry t LEFT JOIN events e
                  ON e.id=t.event_id AND e.installation=t.installation AND e.operation=t.operation
                  AND e.kind='telemetry' AND e.outcome='applied' AND e.sent_at=t.observed
                WHERE e.id IS NULL OR t.source NOT IN ('Counted','Reported','Estimated','Unavailable')
                  OR t.level NOT IN ('run','turn','request','step') LIMIT 1
                """, tx) != null)
                throw new InvalidDataException("A measurement has an invalid source or event reference.");
            var query = Query(tab, schema);
            using var cmd = db.Cmd(query.Sql, tx);
            using var reader = cmd.ExecuteReader();
            string[] columns = Enumerable.Range(0, reader.FieldCount).Select(reader.GetName).ToArray();
            int installation = reader.GetOrdinal("installation");
            List<string[]> rows = [];
            while (reader.Read())
            {
                token.ThrowIfCancellationRequested();
                if (scope != "global" && reader.GetString(installation) != scope)
                    throw new InvalidDataException("A projected row has a different owner.");
                var row = new string[columns.Length];
                for (int i = 0; i < row.Length; i++)
                    row[i] = Convert.ToString(reader.GetValue(i), CultureInfo.InvariantCulture) ?? "";
                if (row.Any(cell => cell.Contains(filter, StringComparison.OrdinalIgnoreCase))) rows.Add(row);
            }
            return new(scope, tab, filter, file, schema, observed, query.Retention, columns, [.. rows],
                ["database path", "filter", "installation", .. query.Sensitive], query.Notice);
        });

    private sealed record Projection(string Sql, string Retention, string[] Sensitive, string Notice);

    private static Projection Query(string tab, int schema) => tab switch {
        "Logs" => new($"""
            SELECT e.installation, e.operation, l.severity, l.code, {(schema == 1 ? "'legacy'" : "l.component")} AS component,
                   l.duration_ms, e.sent_at, e.processed_at, e.id
            FROM events e JOIN logs l ON l.event_id=e.id WHERE e.kind='log'
            ORDER BY e.sent_at DESC, e.id
            """, schema == 1 ? "Legacy log details retained." : "Log details expire 30 days after processing on a writer sweep.",
            ["operation", "component", "code", "id"], "Times are Unix milliseconds."),
        "Catalog" => new("""
            SELECT installation, type, name, version, source_state, source, revision, hash, observed_at
            FROM catalog_current ORDER BY installation, type, name, version, source
            """, "Latest view from retained catalog observations.", ["name", "source", "revision", "hash"],
            "Recorded source state only. No live checks or permissions. Times are Unix milliseconds."),
        "Bridge" => new("""
            SELECT installation, workspace, project, pair, platform, connections, disconnections,
                   sent, received, last_seen, chat_ref
            FROM bridge_summary ORDER BY last_seen DESC, installation, pair, platform, chat_ref
            """, "Summary from retained Bridge events.", ["workspace", "project", "pair", "chat_ref"],
            "Last seen is in Unix milliseconds. No messages or invitation codes."),
        "Usage" => new("""
            SELECT operation, level, sample, turn, source, tokens, input_tokens, cached_input_tokens, output_tokens,
                   elapsed_ms, status, retry_of, attempt, request, parent, observations, revision, observed, installation
            FROM telemetry ORDER BY installation, operation, turn,
                CASE level WHEN 'run' THEN 0 WHEN 'turn' THEN 1 WHEN 'request' THEN 2 ELSE 3 END,
                CASE sample WHEN 'original' THEN 0 WHEN 'prepared' THEN 1 ELSE 2 END, observed, sample
            """, "Current T13 measurements from retained events.", ["operation", "sample", "turn", "request", "parent", "retry_of", "revision"],
            "Operation identifies the run. Blank counts are missing or inapplicable. Keep turn and request totals separate. Observed is in Unix milliseconds."),
        _ => throw new ArgumentException("Unknown laboratory view.")
    };

    public Task ExportAsync(LabView view, string destination, CancellationToken token) =>
        ExportAsync(view, destination, token, null);

    internal Task ExportAsync(LabView view, string destination, CancellationToken token, Action? beforePublish) =>
        Task.Run(async () =>
        {
            if (!snapshots.TryGetValue(view, out var snapshot))
                throw new InvalidDataException("Select a view from this laboratory before exporting.");
            string lab = VerifyLab(root);
            string name = Path.GetFileName(destination);
            RecoveryFiles.CheckName(name);
            if (!Path.IsPathFullyQualified(destination) || !Path.GetExtension(name).Equals(".json", StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("Choose an absolute path to a new JSON file.");
            string parent = RecoveryFiles.Folder(Path.GetDirectoryName(destination)!);
            string target = Path.Combine(parent, name);
            RecoveryFiles.Outside(lab, target);
            if (Path.Exists(target)) throw new IOException("The export destination already exists.");
            if (snapshot.Tab == "Documents")
            {
                LabView current;
                try { current = Documents(lab, snapshot.Scope, snapshot.Filter, token); }
                catch (SqliteException ex) when (token.IsCancellationRequested)
                {
                    throw new OperationCanceledException("Export cancelled.", ex, token);
                }
                if (current.Path != snapshot.Path || current.Schema != snapshot.Schema ||
                    !current.Sensitive.SequenceEqual(snapshot.Sensitive) || !current.Columns.SequenceEqual(snapshot.Columns) ||
                    current.Rows.Length != snapshot.Rows.Length ||
                    !current.Rows.Zip(snapshot.Rows).All(pair => pair.First.SequenceEqual(pair.Second)))
                    throw new InvalidDataException("Document results have changed. Refresh before exporting.");
            }
            string stage = Path.Combine(parent, $".vaw-view-{Guid.NewGuid():N}.tmp");
            token.ThrowIfCancellationRequested();
            var stream = new FileStream(stage, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, true);
            try
            {
                await using (stream)
                    await JsonSerializer.SerializeAsync(stream, snapshot, JsonSerializerOptions.Web, token);
                beforePublish?.Invoke();
                token.ThrowIfCancellationRequested();
                File.Move(stage, target);
            }
            catch
            {
                File.Delete(stage);
                throw;
            }
        }, token);
}
