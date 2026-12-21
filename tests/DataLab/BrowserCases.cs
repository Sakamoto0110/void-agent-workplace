using System.Diagnostics;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public static class BrowserCases
{
    private const string RunId = "pilot-01";
    private static Dictionary<string, string> Stores(string root) => new() {
        ["global"] = Path.Combine(root, "databases"),
        ["team"] = Path.Combine(root, "team", ".governance", "databases"),
        ["standalone"] = Path.Combine(root, "standalone", ".governance", "databases")
    };

    public static void Populate(string root)
    {
        root = RecoveryFiles.Folder(root, destination: true);
        var stores = Stores(root);
        using (var global = new DataStore(stores["global"]))
        using (var team = new DataStore(stores["team"], "team"))
        using (var standalone = new DataStore(stores["standalone"], "standalone"))
        {
            DomainCases.Run(item =>
            {
                global.Write([item]);
                if (item.InstallationId == "team" && item.Kind is "catalog" or "bridge" or "log")
                    team.Write([item]);
            }, global.Db);
            standalone.Write([Cases.Log("standalone-ready") with { InstallationId = "standalone" }]);
            team.Write([Cases.Log("team-ready") with {
                OperationId = RunId, Version = 2, Body = JsonSerializer.SerializeToElement(new {
                    severity = "warn", code = "usage.partial", component = "research", durationMs = 45
                })
            }]);
            string report = Path.Combine(Directory.CreateDirectory(Path.Combine(root, RunId)).FullName, "metrics.js");
            File.WriteAllText(report, TelemetryCases.Snapshot(0));
            team.Write(Telemetry.Import(report, RunId, "team")
                .Where(item => item.Body.GetProperty("level").GetString() == "run").ToArray());
            File.WriteAllText(report, TelemetryCases.Snapshot(2));
            team.Write(Telemetry.Import(report, RunId, "team").ToArray());
        }
        File.WriteAllText(Path.Combine(root, "vaw-data-lab.json"), """{"version":1,"isolated":true}""");
    }

    private static void Check(bool ok, [System.Runtime.CompilerServices.CallerArgumentExpression(nameof(ok))] string? label = null)
    {
        if (!ok) throw new InvalidOperationException("Laboratory browser check failed: " + label);
    }

    private static void Reject<T>(Action run, string message = "") where T : Exception
    {
        try { run(); }
        catch (T ex) when (ex.Message.Contains(message, StringComparison.OrdinalIgnoreCase)) { return; }
        throw new InvalidOperationException($"Expected {typeof(T).Name} {message}.");
    }

    public static void Run(string tempDir)
    {
        string root = Path.Combine(tempDir, "browser #1");
        Populate(root);
        var stores = Stores(root);
        var browser = new LabBrowser(root);
        LabView Read(string scope, string tab, string filter = "") =>
            browser.ReadAsync(scope, tab, filter, default).GetAwaiter().GetResult();
        Check(browser.Scopes.SequenceEqual(["global", "team", "standalone"]));
        Reject<ArgumentException>(() => Read("../global", "Logs"));
        Reject<ArgumentException>(() => Read("team", "events"));
        var logs = Read("team", "Logs", "WARN");
        Check(logs is { Scope: "team", Schema: 2, Filter: "WARN", Rows.Length: 1 } &&
            logs.Path == Path.Combine(stores["team"], "main.sqlite") && logs.Observed != default &&
            logs.Retention.Contains("30 days") && logs.Rows[0].Contains("research") && logs.Rows[0].Contains("usage.partial"));
        Check(Read("team", "Logs", "%' OR 1=1").Rows.Length == 0);
        Check(Read("global", "Logs").Rows.Length == 1);
        Check(Read("standalone", "Logs").Rows.Single().Contains("standalone-ready"));
        Check(Read("standalone", "Catalog").Rows.Length == 0);
        Check(Read("global", "Catalog", "changed").Rows.Single().Contains("fixtures/skill.json"));
        Check(Read("team", "Catalog", "missing").Rows.Single().Contains("fixtures/package.json"));
        var bridge = Read("team", "Bridge");
        Check(bridge.Rows.Single().Contains("suite") && bridge.Rows[0][Array.IndexOf(bridge.Columns, "project")] == "");
        Check(Read("global", "Usage").Rows.Length == 0);
        var usage = Read("team", "Usage", RunId);
        Check(usage.Rows.Length == 9);
        CompareMeasurements(usage, Path.Combine(root, RunId, "metrics.js"), stores, Path.Combine(tempDir, "browser-history"));
        Export(browser, logs, usage, root, tempDir);
        DocumentExport(browser, root, tempDir);
        foreach (string path in stores.Values) RecoveryFiles.ExactEntries(path, ["main.sqlite"]);

        Reject<OperationCanceledException>(() => browser.ReadAsync("team", "Logs", "", new(true)).GetAwaiter().GetResult());
        using (var active = new DataStore(stores["team"], "team"))
        using (var tx = active.Db.BeginTransaction())
        {
            active.Db.Exec("UPDATE logs SET code='uncommitted'", tx);
            Check(Read("team", "Logs", "usage.partial").Rows.Length == 1);
            Check(Read("team", "Logs", "uncommitted").Rows.Length == 0);
        }
        using (File.Open(logs.Path, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
        {
            Reject<IOException>(() => Read("team", "Logs"), "locked");
            Check(Read("standalone", "Logs").Rows.Length == 1);
        }
        using (var other = new DataStore(stores["standalone"], "standalone"))
            other.Db.Exec("UPDATE store_meta SET owner='team'");
        Reject<InvalidDataException>(() => Read("standalone", "Logs"), "ownership");
        File.WriteAllText(Path.Combine(stores["standalone"], "main.sqlite"), "damaged");
        Reject<IOException>(() => Read("standalone", "Logs"), "unreadable");
        Check(Read("team", "Usage").Rows.Length == 9);
        File.Delete(Path.Combine(stores["standalone"], "main.sqlite"));
        Reject<IOException>(() => Read("standalone", "Logs"), "unavailable");
        RecoveryFiles.ExactEntries(stores["standalone"], []);
        using (var team = new DataStore(stores["team"], "team"))
        {
            team.Db.Exec("UPDATE telemetry SET source='PRIVATE' WHERE sample='prepared'");
            Reject<InvalidDataException>(() => Read("team", "Usage"), "measurement");
            team.Db.Exec("UPDATE telemetry SET source='Estimated',event_id='orphan' WHERE sample='prepared'");
            Reject<InvalidDataException>(() => Read("team", "Usage"), "measurement");
        }
        File.WriteAllText(Path.Combine(root, "vaw-data-lab.json"), """{"version":1,"isolated":false}""");
        Reject<InvalidDataException>(() => Read("team", "Logs"), "isolated");
        Console.WriteLine("PASS laboratory views: three scopes, nine T13 and T05 readings, filtered JSON, revocation, cancellation, cold and busy stores, lock, damage, absence and owner checks");
    }

    private static void DocumentExport(LabBrowser browser, string root, string tempDir)
    {
        string sources = Path.Combine(root, "sources", "vaw");
        string docs = Directory.CreateDirectory(Path.Combine(sources, "docs")).FullName;
        string manifest = Path.Combine(docs, "search-scope.json");
        string revision = new('a', 40);
        File.WriteAllText(Path.Combine(sources, "revision.txt"), revision);
        File.WriteAllText(Path.Combine(docs, "guide.md"), "# Guide\n\nReview the status here.");
        File.WriteAllText(manifest, """
            {"scope":"vaw","repository":"VAW","default":"exclude",
             "sources":[{"id":"guide","kind":"doc","path":"docs/guide.md"}]}
            """);
        using (var store = new DataStore(Stores(root)["global"]))
            DocumentIndex.Refresh(store, [SearchScope.Load(sources, revision, "clean")]);
        LabView Find() => browser.ReadAsync("global", "Documents", "status", default).GetAwaiter().GetResult();
        var view = Find();
        Check(view.Rows.Single().Contains("docs/guide.md"));
        string approved = Path.Combine(tempDir, "guide.json");
        browser.ExportAsync(view, approved, default).GetAwaiter().GetResult();
        Check(File.ReadAllText(approved).Contains("Review the status here."));
        // Revoke the only source without rebuilding the stored index.
        File.WriteAllText(manifest, """{"scope":"vaw","repository":"VAW","default":"exclude","sources":[]}""");
        Check(Find().Rows.Length == 0);
        string revoked = Path.Combine(tempDir, "revoked.json");
        Reject<InvalidDataException>(() => browser.ExportAsync(view, revoked, default).GetAwaiter().GetResult(), "refresh");
        Check(!Path.Exists(revoked) && !Directory.EnumerateFiles(tempDir, ".vaw-view-*.tmp").Any());
    }

    // Compare every displayed value directly to the report, independently of the
    // telemetry importer. Missing counters stay blank. A reported zero stays zero.
    private static void CompareMeasurements(LabView usage, string file, Dictionary<string, string> stores, string history)
    {
        Check(usage.Columns.SequenceEqual([
            "operation", "level", "sample", "turn", "source", "tokens", "input_tokens", "cached_input_tokens",
            "output_tokens", "elapsed_ms", "status", "retry_of", "attempt", "request", "parent", "observations",
            "revision", "observed", "installation"
        ]));
        string report = File.ReadAllText(file);
        using var parsed = JsonDocument.Parse(report["document.currentScript.snapshot = ".Length..^1]);
        var data = parsed.RootElement;
        static string Field(JsonElement item, string name) => item.TryGetProperty(name, out var value) ? value.ToString() : "";
        var expected = new List<string[]>();
        void Add(JsonElement item, string level, string sample, string turn, string source, string time, string revision = "")
        {
            expected.Add([RunId, level, sample, turn, source, Field(item, "tokens"), Field(item, "inputTokens"),
                Field(item, "cachedInputTokens"), Field(item, "outputTokens"), Field(item, "ms"),
                Field(item, level == "step" ? "outcome" : "status"), Field(item, "retryOf"), Field(item, "attempt"),
                Field(item, "request"), Field(item, "parent"), Field(item, "observations"), revision, time, "team"]);
        }
        foreach (string key in new[] { "original", "prepared", "output" })
        {
            var run = data.GetProperty(key);
            Add(run, "run", key, "", Field(run, "source"), data.GetProperty("observed").GetDateTimeOffset().ToUnixTimeMilliseconds().ToString());
        }
        foreach (var turn in data.GetProperty("turns").EnumerateArray())
        {
            string id = Field(turn, "id"), observed = Field(turn, "observed");
            var summary = turn.GetProperty("usage");
            Add(summary, "turn", id, id, Field(summary, "status") == "Unavailable" ? "Unavailable" : "Reported",
                observed, Field(turn, "revision"));
            foreach (var request in turn.GetProperty("requests").EnumerateArray())
                Add(request, "request", Field(request, "id"), id, "Reported", observed);
        }
        foreach (var step in data.GetProperty("steps").EnumerateArray())
            Add(step, "step", Field(step, "id"), Field(step, "turn"), Field(step, "source"), Field(step, "time"));
        Check(expected.Count == usage.Rows.Length && expected.All(row => usage.Rows.Count(row.SequenceEqual) == 1));

        Inspection.Export(stores, ["team"], usage.Columns, history, "abcdef0123456789", false);
        Inspection.Verify(history);
        using var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = Path.Combine(history, "inspect.sqlite"), Mode = SqliteOpenMode.ReadOnly, Pooling = false
        }.ToString());
        db.Open();
        using var cmd = db.Cmd("SELECT * FROM history WHERE level IS NOT NULL");
        using var reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            var row = Enumerable.Range(0, reader.FieldCount).Select(i => reader.GetValue(i).ToString()).ToArray();
            Check(expected.RemoveAll(item => item.SequenceEqual(row)) == 1);
        }
        Check(expected.Count == 0);
    }

    private static void Export(LabBrowser browser, LabView logs, LabView usage, string root, string tempDir)
    {
        string target = Path.Combine(tempDir, "selection.json");
        void Save(LabView view, string file) => browser.ExportAsync(view, file, default).GetAwaiter().GetResult();
        Reject<InvalidDataException>(() => Save(logs with { Scope = "global" }, target));
        Reject<InvalidDataException>(() => Save(logs, "relative.json"));
        Reject<IOException>(() => Save(logs, Path.Combine(root, "extra.json")));
        Reject<OperationCanceledException>(() => browser.ExportAsync(logs, target, new(true)).GetAwaiter().GetResult());
        using var stop = new CancellationTokenSource();
        Reject<OperationCanceledException>(() => browser.ExportAsync(usage, target, stop.Token, () =>
        {
            Check(Directory.EnumerateFiles(tempDir, ".vaw-view-*.tmp").Count() == 1);
            stop.Cancel();
        }).GetAwaiter().GetResult());
        Check(stop.IsCancellationRequested && !Path.Exists(target) && !Directory.EnumerateFiles(tempDir, ".vaw-view-*.tmp").Any());
        string expected = JsonSerializer.Serialize(logs, JsonSerializerOptions.Web);
        logs.Rows[0][0] = "PRIVATE";
        Save(logs, target);
        Reject<IOException>(() => Save(usage, target));
        Check(File.ReadAllText(target) == expected && !expected.Contains("work.completed"));
        var metrics = Path.Combine(tempDir, "measurements.json");
        Save(usage, metrics);
        string output = File.ReadAllText(metrics);
        Check(output == JsonSerializer.Serialize(usage, JsonSerializerOptions.Web));
        foreach (string excluded in new[] { "PRIVATE", "Missing usage baseline", "Character ratio", "o200k_base" })
            Check(!output.Contains(excluded));

        string link = Path.Combine(tempDir, "browser-link");
        using var process = Process.Start(new ProcessStartInfo("pwsh") {
            UseShellExecute = false, CreateNoWindow = true,
            ArgumentList = { "-NoProfile", "-NonInteractive", "-Command",
                "New-Item -ItemType Junction -Path $env:VAW_TEST_LINK -Target $env:VAW_TEST_TARGET -ErrorAction Stop | Out-Null" },
            Environment = { ["VAW_TEST_LINK"] = link, ["VAW_TEST_TARGET"] = root }
        })!;
        process.WaitForExit();
        Check(process.ExitCode == 0 && new DirectoryInfo(link).LinkTarget != null);
        try
        {
            Reject<IOException>(() => Save(usage, Path.Combine(link, "extra.json")));
            Reject<IOException>(() => new LabBrowser(link).ReadAsync("team", "Logs", "", default).GetAwaiter().GetResult());
            Check(!Path.Exists(Path.Combine(root, "extra.json")));
        }
        finally { Directory.Delete(link); }
    }
}
