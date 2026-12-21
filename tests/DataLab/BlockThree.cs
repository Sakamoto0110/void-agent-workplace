using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

internal static class BlockThree
{
    private static readonly string[] Fields = [
        "owner", "installation", "operation", "id", "kind", "outcome", "revision", "level", "sample",
        "turn", "source", "tokens", "input_tokens", "cached_input_tokens", "output_tokens", "observations",
        "status", "retry_of", "attempt", "request", "parent", "elapsed_ms"
    ];

    private static void Check(bool ok, [System.Runtime.CompilerServices.CallerArgumentExpression(nameof(ok))] string? test = null)
    {
        if (!ok) throw new InvalidDataException("Block 3 failed: " + test);
    }

    internal static void Run(string root, string runtime, string run, string revision)
    {
        root = Path.GetFullPath(root);
        if (Directory.Exists(root) || File.Exists(root)) throw new IOException("Choose a new laboratory directory.");
        var input = new DirectoryInfo(run);
        string operation = input.Name;
        var measurements = Telemetry.Import(Path.Combine(input.FullName, "metrics.js"), operation, "team").ToArray();
        var revisions = measurements.Where(x => x.Body.GetProperty("level").GetString() == "turn")
            .Select(x => x.Body.GetProperty("revision").GetString()).Distinct().ToArray();
        if (revisions.Length != 1 || revisions[0]?.Length is not (40 or 64))
            throw new InvalidDataException("Use a single-revision report with a full source commit for the rehearsal.");
        var stores = new Dictionary<string, string> {
            ["global"] = Path.Combine(root, "databases"),
            ["team"] = Path.Combine(root, "team", ".governance", "databases"),
            ["standalone"] = Path.Combine(root, "standalone", ".governance", "databases")
        };
        string backup = Path.Combine(root, "backup"), restored = Path.Combine(root, "restored");
        string filtered = Path.Combine(root, "filtered"), redacted = Path.Combine(root, "pseudonymous");
        WriteRing Ring(DataStore store, int count) => new(store, count, 8, 262144, TimeSpan.FromSeconds(5));
        var start = new Envelope("source", "team", operation, "operation", measurements.Min(x => x.SentAt),
            JsonSerializer.SerializeToElement(new { source = "vaw", revision = revisions[0] }));
        var pending = EvolutionCases.Current("after-restore") with { OperationId = operation, SentAt = start.SentAt };
        TraceEntry[] before;
        CatalogReport catalogs;
        Dictionary<string, string[]> committed = [];
        string[] readings;
        using (var global = new DataStore(stores["global"]))
        using (var team = new DataStore(stores["team"], "team"))
        using (var standalone = new DataStore(stores["standalone"], "standalone"))
        using (var pool = Ring(global, 5))
        using (var local = Ring(team, 3))
        using (var unrelated = Ring(standalone, 3))
        {
            DomainCases.Run(e => global.Write([e]), global.Db);
            catalogs = Catalogs.Rebuild(global, Path.GetFullPath(runtime), revision);
            var repeated = Catalogs.Rebuild(global, Path.GetFullPath(runtime), revision);
            Check(catalogs is { Installations: > 0, Capabilities: > 0, Skills: > 0, Packages: > 0, MissingIndexes: 0 });
            Check(repeated.Written == 0 && repeated.Missing == catalogs.Missing);
            Check(global.Db.Value("SELECT count(*) FROM validation_history") == "2");
            Check(global.Db.Value("SELECT count(*) FROM validation_timeline") == "5");

            global.Write([start, start with { Id = "other", InstallationId = "standalone" }]);
            Check(unrelated.TryEnqueue(start with { InstallationId = "standalone" }) && unrelated.FlushOne(true));
            Check(local.TryEnqueue(start) && local.FlushOne(true));
            long initial = global.Count();
            for (int pass = 0; pass < 2; pass++)
            {
                foreach (var chunk in measurements.Chunk(8))
                    Check(pool.TryEnqueueBatch(chunk) && pool.FlushOne(true));
                Check(global.Count() == initial + measurements.Length);
            }
            readings = Readings(global.Db, "telemetry", operation);
            Check(readings.Length == measurements.Length);

            // The global transaction committed. Its source segment is still sealed.
            // A different, partially filled local segment has never been applied.
            var replay = pending with { Id = "unacknowledged" };
            Check(pool.TryEnqueue(replay) && local.TryEnqueue(pending));
            pool.Fault = phase => { if (phase == "after-apply") throw new OperationCanceledException(); };
            try { pool.FlushOne(true); throw new InvalidDataException("Expected interruption."); }
            catch (OperationCanceledException) { }
            before = OperationTrace.Read(global, team, "team", operation);
            Check(before.Length == measurements.Length + 3 && before.Count(x => x.Kind == "operation" &&
                x.Source == "vaw" && x.Revision == revisions[0]) == 2 && before.Count(x => x.Owner == "local") == 1);
            Check(before.Count(x => x.Level != null) == measurements.Length);
            try
            {
                OperationTrace.Read(global, standalone, "team", operation);
                throw new InvalidOperationException("Wrong local owner accepted.");
            }
            catch (InvalidDataException) { }
            committed.Add("global", global.EventIds());
            committed.Add("team", team.EventIds());
            committed.Add("standalone", standalone.EventIds());
        }
        Inspection.Export(stores, ["team"], Fields, filtered, revision, false);
        Inspection.Export(stores, ["team"], Fields, redacted, revision, true);
        Inspection.Verify(filtered);
        Inspection.Verify(redacted);
        using (var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = Path.Combine(filtered, "inspect.sqlite"), Mode = SqliteOpenMode.ReadOnly, Pooling = false
        }.ToString()))
        {
            db.Open();
            Check(db.Value("SELECT count(*) FROM history WHERE installation <> 'team' OR id='other'") == "0");
            Check(db.Value("SELECT count(*) FROM history WHERE operation=$p0", null, operation) == before.Length.ToString());
            Check(readings.SequenceEqual(Readings(db, "history", operation)));
        }
        Recovery.Backup(stores, backup, revision);
        Recovery.Restore(backup, restored);
        using (var global = new DataStore(Path.Combine(restored, "global")))
        using (var team = new DataStore(Path.Combine(restored, "team"), "team"))
        using (var standalone = new DataStore(Path.Combine(restored, "standalone"), "standalone"))
        using (var pool = Ring(global, 5))
        using (var local = Ring(team, 3))
        using (var unrelated = Ring(standalone, 3))
        {
            Check(committed["global"].SequenceEqual(global.EventIds()) && committed["team"].SequenceEqual(team.EventIds())
                && committed["standalone"].SequenceEqual(standalone.EventIds()));
            Check(before.SequenceEqual(OperationTrace.Read(global, team, "team", operation)));
            Check(pool.FlushOne(true) && !pool.FlushOne(true) && local.FlushOne(true) && !local.FlushOne(true));
            Check(!unrelated.FlushOne(true) && committed["global"].SequenceEqual(global.EventIds()));
            var after = OperationTrace.Read(global, team, "team", operation);
            Check(after.Single(x => x.Id == pending.Id) is { Owner: "local", Component: "bridge" });
            Check(before.SequenceEqual(after.Where(x => x.Id != pending.Id)));
            Check(readings.SequenceEqual(Readings(global.Db, "telemetry", operation)));
            var result = new {
                revision, measuredRevision = revisions[0], operation, fixtureInstallation = "team", catalogs,
                measurements = readings.Length, imports = 2, beforeReplay = before.Length, afterReplay = after.Length,
                committed = committed.ToDictionary(x => x.Key, x => x.Value.Length),
                replayed = 1, newlyDelivered = 1, databases = 14, complete = true
            };
            File.WriteAllText(Path.Combine(root, "review.json"), JsonSerializer.Serialize(result,
                new JsonSerializerOptions { WriteIndented = true }));
            Console.WriteLine($"PASS block 3, {readings.Length} measurements, {catalogs.Written} observations, two exports, 14 databases restored");
        }
    }

    // Compare values, null gaps, request identities, sources and retries, without
    // adding local estimates to client usage or counting both turns and requests.
    private static string[] Readings(SqliteConnection db, string table, string operation)
    {
        string columns = string.Join(',', Fields.SkipWhile(x => x != "level"));
        using var cmd = db.Cmd($"""
            SELECT json_array({columns}) FROM {table}
            WHERE installation='team' AND operation=$p0 AND level IS NOT NULL ORDER BY level,turn,sample
            """, null, operation);
        using var reader = cmd.ExecuteReader();
        var rows = new List<string>();
        while (reader.Read()) rows.Add(reader.GetString(0));
        return rows.ToArray();
    }
}
