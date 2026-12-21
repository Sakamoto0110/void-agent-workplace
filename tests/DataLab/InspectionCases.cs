using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public static class InspectionCases
{
    private const string Revision = "abcdef0123456789";
    private static readonly string[] Fields = [
        "owner", "installation", "operation", "id", "kind", "sent_at", "processed_at", "outcome",
        "severity", "code", "duration_ms", "observed", "level", "sample", "turn", "source", "tokens",
        "input_tokens", "cached_input_tokens", "output_tokens", "observations", "status", "retry_of",
        "attempt", "request", "parent", "elapsed_ms", "revision"
    ];

    public static void Run(string tempDir)
    {
        string root = Directory.CreateDirectory(Path.Combine(tempDir, "inspection")).FullName;
        string At(string name) => Path.Combine(root, name);
        using var global = new DataStore(At("runtime"));
        using var local = new DataStore(At("local"), "team");
        using var other = new DataStore(At("other"), "foreign-private");
        var stores = new Dictionary<string, string> {
            ["global"] = global.Folder, ["team"] = local.Folder, ["foreign-private"] = other.Folder
        };
        TelemetryCases.Run(row => global.Write([row]), global.Db, root);
        global.Write([Cases.Log("global-visible"), Cases.Log("foreign-private") with { InstallationId = "foreign-private" }]);
        local.Write([Cases.Log("local-visible")]);
        other.Write([Cases.Log("foreign-local") with { InstallationId = "foreign-private" }]);
        global.Db.Exec("""
            ALTER TABLE events ADD COLUMN prompt TEXT NOT NULL DEFAULT 'PRIVATE';
            ALTER TABLE telemetry ADD COLUMN reply TEXT NOT NULL DEFAULT 'PRIVATE';
            UPDATE telemetry SET method='PRIVATE', tokenizer='PRIVATE';
            """);
        // All but one global event plus one selected local event.
        long expected = global.Count();
        using (var writer = global.Db.BeginTransaction())
        {
            global.Db.Exec("UPDATE logs SET duration_ms=777 WHERE event_id='global-visible'", writer);
            Inspection.Export(stores, ["team"], Fields, At("filtered"), Revision, false);
            writer.Commit();
        }
        Inspection.Verify(At("filtered"));
        CheckHistory(At("filtered"), expected, false);
        Exclude(At("filtered"), "PRIVATE", "foreign-private", "foreign-local", global.StoreId, local.StoreId);
        Inspection.Export(stores, ["team"], Fields, At("anonymous"), Revision, true);
        CheckHistory(At("anonymous"), expected, true);
        Exclude(At("anonymous"), "PRIVATE", "foreign-private", "team", "pilot-01", "op-1", "local-visible",
            "global-visible", "work.completed", "lookup", "expand", "t13-", "Codex", "fixture");

        Inspection.Export(stores, ["team", "foreign-private"], ["severity", "duration_ms"], At("minimal"), Revision, false);
        Exclude(At("minimal"), "team", "foreign-private", "work.completed", "pilot-01", "PRIVATE");
        using (var db = Read(At("minimal")))
        {
            Expect(db, "SELECT group_concat(name) FROM pragma_table_info('history')", "severity,duration_ms");
            Expect(db, "SELECT count(*) FROM history WHERE severity='info'", "4");
        }

        string failed = At("failed");
        void Fail(Action run)
        {
            try { run(); }
            catch (Exception ex) when (ex is InvalidDataException or IOException or OperationCanceledException or SqliteException)
            {
                if (Path.Exists(failed) || Directory.EnumerateDirectories(root, ".partial-*").Any())
                    throw new Exception("A failed inspection left a partial result.");
                return;
            }
            throw new Exception("Expected inspection failure.");
        }
        Fail(() => Inspection.Export(stores, [], Fields, failed, Revision, false));
        Fail(() => Inspection.Export(stores, ["team"], [], failed, Revision, false));
        foreach (var counter in new[] { "tokens", "input_tokens", "cached_input_tokens", "output_tokens", "observations" })
        {
            Fail(() => Inspection.Export(stores, ["team"], ["level", counter], failed, Revision, false));
            Fail(() => Inspection.Export(stores, ["team"], ["source", counter], failed, Revision, false));
        }
        foreach (var forbidden in new[] { "prompt", "method", "digest", "*", "id) FROM events; --" })
            Fail(() => Inspection.Export(stores, ["team"], ["id", forbidden], failed, Revision, false));
        Fail(() => Inspection.Export(stores, ["team"], Fields, At("filtered"), Revision, true));
        Fail(() => Inspection.Export(stores, ["team"], Fields, Path.Combine(other.Folder, "nested"), Revision, false));
        string manifestPath = Path.Combine(At("filtered"), "manifest.json");
        string original = File.ReadAllText(manifestPath);
        void RejectEdit(Action<JsonObject> edit)
        {
            var manifest = JsonNode.Parse(original)!.AsObject();
            edit(manifest);
            File.WriteAllText(manifestPath, manifest.ToJsonString());
            Fail(() => Inspection.Verify(At("filtered")));
        }
        RejectEdit(m => m["anonymized"] = true);
        RejectEdit(m => {
            m["anonymized"] = true;
            m["timeBasis"] = "Milliseconds relative to first selected timestamp";
        });
        RejectEdit(m => m["sourceRevision"] = "1122334455");
        RejectEdit(m => m["omissions"]![0] = "Nothing omitted");
        File.WriteAllText(manifestPath, original);
        Inspection.Verify(At("filtered"));
        int copied = 0;
        Fail(() => Inspection.Export(stores, ["team"], Fields, failed, Revision, false,
            () => { if (++copied == 3) throw new OperationCanceledException(); }));
        if (copied != 3) throw new Exception("Interruption was not exercised.");
        stores["missing"] = At("missing");
        Fail(() => Inspection.Export(stores, ["team", "missing"], Fields, failed, Revision, false));
        Fail(() => Inspection.Export(stores, ["team"], Fields, At("missing"), Revision, false));
        if (Path.Exists(At("missing"))) throw new Exception("Read-only inspection created a missing source.");
        stores["team"] = other.Folder;
        Fail(() => Inspection.Export(stores, ["team"], Fields, failed, Revision, false));
        stores["team"] = local.Folder;
        stores["legacy"] = Directory.CreateDirectory(At("legacy")).FullName;
        using (var old = Sql.Open(Path.Combine(stores["legacy"], "main.sqlite"), true))
        {
            using (var tx = old.BeginTransaction())
            {
                DataStore.InitializeV1(old, tx, "legacy");
                old.Exec("""
                    INSERT INTO events VALUES('old','legacy','op-1','log',1,'fixture','applied',1);
                    INSERT INTO logs VALUES('old','info','work.completed',123);
                    """, tx);
                tx.Commit();
            }
            string revision = new('a', 40);
            global.Write([new("new", "legacy", "op-1", "operation", Cases.Epoch,
                JsonSerializer.SerializeToElement(new { source = "PRIVATE", revision }))]);
            Inspection.Export(stores, ["legacy"], ["operation", "revision", "duration_ms"], At("mixed"), Revision, false);
            Expect(old, "PRAGMA user_version", "1");
            using var mixed = Read(At("mixed"));
            Expect(mixed, "SELECT a.revision FROM history a JOIN history b USING(operation) WHERE b.duration_ms=123 AND a.revision IS NOT NULL", revision);
            Exclude(At("mixed"), "PRIVATE");
            old.Exec("PRAGMA user_version=99");
            Fail(() => Inspection.Export(stores, ["legacy"], Fields, failed, Revision, false));
        }
        global.Db.Exec("UPDATE telemetry SET source='PRIVATE' WHERE sample='prepared'");
        Fail(() => Inspection.Export(stores, ["team"], Fields, failed, Revision, true));
        global.Db.Exec("UPDATE telemetry SET source='Estimated' WHERE sample='prepared'; UPDATE telemetry SET event_id='orphan' WHERE sample='output'");
        Fail(() => Inspection.Export(stores, ["team"], Fields, failed, Revision, true));
        File.WriteAllText(Path.Combine(At("minimal"), "inspect.sqlite"), "damaged");
        Fail(() => Inspection.Verify(At("minimal")));
        ColdCapture(root, Fail);
        Console.WriteLine($"PASS inspection: {expected} selected events, nine current measurements, busy writer, " +
            "anonymous joins, narrow fields, mixed schemas, unavailable and wrong owners, interruption, " +
            "damaged export, manifest binding, junction rejection and cold backup after inspection");
    }

    private static void ColdCapture(string root, Action<Action> reject)
    {
        var cold = Path.Combine(root, "cold #1");
        var stores = new Dictionary<string, string> {
            ["global"] = Path.Combine(cold, "runtime"), ["team"] = Path.Combine(cold, "team")
        };
        using (var global = new DataStore(stores["global"])) global.Write([Cases.Log("global-cold")]);
        using (var local = new DataStore(stores["team"], "team")) local.Write([Cases.Log("local-cold")]);
        foreach (string path in stores.Values) RecoveryFiles.ExactEntries(path, ["main.sqlite"]);
        var export = Path.Combine(root, "cold-export");
        Inspection.Export(stores, ["team"], Fields, export, Revision, false);
        using (var db = Read(export)) Expect(db, "SELECT count(*) FROM history", "2");
        foreach (string path in stores.Values) RecoveryFiles.ExactEntries(path, ["main.sqlite"]);
        Recovery.Backup(stores, Path.Combine(root, "cold-backup"), Revision);

        // Directory junctions work on Windows without symbolic link privileges.
        string junction = Path.Combine(root, "link");
        var start = new ProcessStartInfo("pwsh") {
            UseShellExecute = false, CreateNoWindow = true,
            ArgumentList = { "-NoProfile", "-NonInteractive", "-Command",
                "New-Item -ItemType Junction -Path $env:VAW_TEST_LINK -Target $env:VAW_TEST_TARGET -ErrorAction Stop | Out-Null" },
            Environment = { ["VAW_TEST_LINK"] = junction, ["VAW_TEST_TARGET"] = cold }
        };
        using var process = Process.Start(start)!;
        process.WaitForExit();
        if (process.ExitCode != 0 || new DirectoryInfo(junction).LinkTarget == null)
            throw new Exception("Failed to create test junction.");
        try
        {
            reject(() => Inspection.Export(stores, ["team"], Fields, Path.Combine(junction, "team", "nested"), Revision, false));
            stores["team"] = Path.Combine(junction, "team");
            reject(() => Inspection.Export(stores, ["team"], Fields, Path.Combine(root, "failed"), Revision, false));
        }
        finally { Directory.Delete(junction); }
    }

    private static SqliteConnection Read(string directory)
    {
        var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = Path.Combine(directory, "inspect.sqlite"), Mode = SqliteOpenMode.ReadOnly, Pooling = false
        }.ToString());
        db.Open();
        return db;
    }

    private static void Expect(SqliteConnection db, string sql, string expected)
    {
        if (db.Value(sql) != expected) throw new Exception("Unexpected inspection result for " + sql);
    }

    private static void CheckHistory(string directory, long expected, bool anonymous)
    {
        using var manifest = JsonDocument.Parse(File.ReadAllText(Path.Combine(directory, "manifest.json")));
        var root = manifest.RootElement;
        if (root.GetProperty("sourceRevision").GetString() != Revision ||
            root.GetProperty("anonymized").GetBoolean() != anonymous ||
            root.GetProperty("sources").GetArrayLength() != 2 || root.GetProperty("rows").GetInt64() != expected ||
            root.GetProperty("omissions").GetArrayLength() < 3)
            throw new Exception("Missing inspection provenance.");
        using var db = Read(directory);
        Expect(db, "SELECT count(*) FROM history", expected.ToString());
        Expect(db, "SELECT duration_ms FROM history WHERE owner='global' AND kind='log'", anonymous ? "777" : "123");
        Expect(db, """
            SELECT count(*) FROM history a JOIN history b USING(installation,operation)
            WHERE a.kind='log' AND a.owner='local' AND b.owner='global' AND a.id!=b.id
            """, "1");
        Expect(db, "SELECT count(*) FROM history WHERE level IS NOT NULL", "9");
        Expect(db, "SELECT count(*) FROM history WHERE source='Unavailable' AND tokens IS NULL AND input_tokens IS NULL", "2");
        Expect(db, "SELECT tokens FROM history WHERE sample='prepared' AND source='Estimated'", "64");
        Expect(db, "SELECT tokens FROM history WHERE sample='original' AND source='Counted'", "0");
        Expect(db, "SELECT sum(input_tokens) FROM history WHERE level='request' AND source='Reported'", "145");
        Expect(db, """
            SELECT count(*) FROM history s
            JOIN history p ON s.parent=p.sample AND p.level='step' AND p.status='Interrupted'
            JOIN history r ON s.request=r.sample AND r.level='request' AND r.retry_of=p.request AND r.attempt=2
            JOIN history t ON t.level='turn' AND t.turn=s.turn AND t.sample=t.turn AND t.revision IS NOT NULL
            WHERE s.level='step' AND s.elapsed_ms=9 AND s.tokens IS NULL AND s.source='Unavailable'
            """, "1");
        if (anonymous)
        {
            Expect(db, "SELECT count(*)>0 FROM history WHERE sent_at=0", "1");
            Expect(db, "SELECT count(*) FROM history WHERE revision='abc123' OR turn='t1' OR request='r1'", "0");
        }
        else Expect(db, "SELECT revision FROM history WHERE sample='t1'", "abc123");
    }

    private static void Exclude(string directory, params string[] secrets)
    {
        foreach (string file in Directory.GetFiles(directory))
        {
            var content = Encoding.Latin1.GetString(File.ReadAllBytes(file));
            if (secrets.Any(content.Contains)) throw new Exception("Unexpected private field in " + Path.GetFileName(file));
        }
    }
}
