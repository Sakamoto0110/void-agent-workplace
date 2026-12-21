using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using static Vaw.Data.InstanceLifecycle;

namespace Vaw.Data;

internal static class InstanceCases
{
    private static readonly InstanceDefinition Team = new("workspace", "team", []);
    private static string Primary(string root) => Path.Combine(root, "main.sqlite");
    private static string Digest(string file) => Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(file)));

    private static void Check(bool value, [CallerArgumentExpression(nameof(value))] string? label = null)
    {
        if (!value) throw new InvalidOperationException(label);
    }

    private static void Reject(Action action, [CallerArgumentExpression(nameof(action))] string? label = null)
    {
        try { action(); }
        catch (Exception e) when (e is IOException or InvalidDataException or SqliteException or
            InvalidOperationException or ArgumentException or JsonException) { return; }
        throw new InvalidOperationException($"Expected rejection: {label}");
    }

    internal static void Run(string root)
    {
        Lifecycle(root);
        Boundaries(root);
        Upgrade(root);
        foreach (string phase in new[] { "after-retire", "after-publish" })
            Interrupt(root, phase);
        Console.WriteLine("PASS process interruption and explicit recovery at both directory swaps");
    }

    private static void Lifecycle(string root)
    {
        string live = Path.Combine(root, "databases"), backup = Path.Combine(root, "backup");
        Check(Execute("create", live, Team) == "Created");
        string original = Digest(Primary(live));
        Check(Execute("create", live, Team) == "Already exists");
        Check(Execute("update", live, Team) == "Already current");
        Check(Execute("check", live, Team) == "Verified");
        Check(original == Digest(Primary(live)));
        string stale = ConfirmationFor("delete", live, Team);
        string id;
        using (var store = DataStore.OpenManaged(live, Team))
        {
            id = store.StoreId;
            store.Write([Cases.Log("saved")]);
            using var ring = store.OpenBuffers();
            Check(ring.TryEnqueue(Cases.Log("queued")));
            Reject(() => Execute("backup", live, Team, backup));
            Reject(() => Execute("delete", live, Team, confirmation: stale));
        }
        Check(!Directory.Exists(backup));
        Reject(() => Execute("delete", live, Team, confirmation: stale));
        Reject(() => Execute("backup", live, Team, Path.Combine(live, "nested")));
        Check(Execute("backup", live, Team, backup) == "Backed up");
        Reject(() => Execute("restore", Path.Combine(root, "foreign"), Team, backup));
        Reject(() => Execute("backup", live, Team, backup));
        string recreate = ConfirmationFor("recreate", live, Team);
        Reject(() => Execute("recreate", live, Team));
        Reject(() => Execute("delete", live, Team, confirmation: recreate));
        Check(Execute("recreate", live, Team, confirmation: recreate) == "Recreated");
        using (var fresh = DataStore.OpenManaged(live, Team))
            Check(fresh.StoreId != id && fresh.Db.Value("SELECT count(*) FROM events") == "0");
        Reject(() => Execute("restore", live, Team, backup));
        string confirm = ConfirmationFor("restore", live, Team, backup);
        Check(Execute("restore", live, Team, backup, confirm).StartsWith("Applied restore"));
        using (var restored = DataStore.OpenManaged(live, Team))
        {
            Check(restored.StoreId == id);
            using var ring = restored.OpenBuffers();
            Check(ring.FlushOne(true));
            Check(restored.Db.Value("SELECT count(*) FROM events WHERE id IN ('saved','queued')") == "2");
        }
        // Simulate irreparable primary damage with an intact VAW ring.
        File.WriteAllText(Primary(live), "corrupt primary database");
        Reject(() => Execute("create", live, Team));
        Reject(() => Execute("repair", live, Team));
        Reject(() => Execute("restore", live, Team, backup, confirm));
        Check(File.ReadAllText(Primary(live)) == "corrupt primary database");
        Reject(() => ConfirmationFor("delete", live, Team with { Id = "other" }));
        Execute("restore", live, Team, backup, ConfirmationFor("restore", live, Team, backup));
        Execute("check", live, Team);
        string remove = ConfirmationFor("delete", live, Team);
        Check(Execute("delete", live, Team, confirmation: remove) == "Deleted");
        Check(!Path.Exists(live));
        Check(Execute("restore", live, Team, backup) == "Restored");
        string digest = Digest(Primary(live));
        confirm = ConfirmationFor("restore", live, Team, backup);
        File.AppendAllText(Path.Combine(backup, "store", "buffers", "b3.sqlite"), "changed");
        Reject(() => Execute("restore", live, Team, backup, confirm));
        Check(digest == Digest(Primary(live)));
        Console.WriteLine("PASS cold backup, pending queue, checksum, restore, delete and recreation confirmations");
    }

    private static void Boundaries(string root)
    {
        string path = Path.Combine(root, "scoped"), partial = Path.Combine(root, "partial");
        var scoped = Team with { Scopes = [new("team", "docs", root)] };
        Execute("create", path, scoped);
        Reject(() => Execute("check", path, Team));
        Reject(() => ConfirmationFor("delete", path, Team));
        Reject(() => ConfirmationFor("recreate", path, scoped with { Id = "other" }));
        string token = ConfirmationFor("delete", path, scoped);
        string main = Primary(path);
        using (File.OpenRead(Path.Combine(path, "buffers", "b3.sqlite")))
            Reject(() => Execute("delete", path, scoped, confirmation: token));
        foreach (var extra in new[] { main + "-wal", Path.Combine(path, "user.txt") })
        {
            File.WriteAllText(extra, "keep");
            Reject(() => Execute("delete", path, scoped, confirmation: token));
            Check(File.ReadAllText(extra) == "keep");
            File.Delete(extra);
        }
        Directory.CreateDirectory(partial);
        File.Copy(main, Primary(partial));
        Reject(() => Execute("create", partial, scoped));
        Reject(() => Execute("update", partial, scoped));
        Reject(() => Execute("delete", partial, scoped, confirmation: token));
        Check(File.Exists(main) && File.Exists(Primary(partial)));
        using (var db = Sql.Open(Path.Combine(path, "buffers", "b1.sqlite"), false))
            db.Exec("UPDATE instance_binding SET digest=$p0", null, new string('0', 64));
        Reject(() => Execute("check", path, scoped));
        Reject(() => Execute("repair", path, scoped));
        Reject(() => ConfirmationFor("delete", path, scoped));

        string global = Path.Combine(root, "global");
        var router = new InstanceDefinition("global", "global", []);
        var changed = router with { Routes = [new("team", "workspace", null, "team-key"),
            new("member", "project", "team", "member-key")] };
        Execute("create", global, router);
        string slot = Path.Combine(global, "buffers", "b1.sqlite");
        string bound = Digest(slot);
        Reject(() => Execute("create", global, changed));
        Check(Execute("update", global, changed).StartsWith("Applied update"));
        Check(Execute("update", global, changed) == "Already current");
        Check(Digest(slot) == bound);
        Check(Directory.GetFiles(Path.Combine(global, "buffers")).Length == 5);
        using (var store = DataStore.OpenManaged(global, changed))
        {
            Check(store.Db.Value("SELECT parent_id FROM installation_routes WHERE id='member'") == "team");
            Indicators(store);
        }
        DataStore.VerifyManaged(global, changed);
        Console.WriteLine("PASS exact scope and layout, open handles, sidecars, route update and global data boundary");
    }

    private static void Indicators(DataStore store)
    {
        var valid = Cases.Log("incident") with {
            Version = 2,
            Body = JsonSerializer.SerializeToElement(new {
                severity = "error", code = "database.integrity", component = "database", durationMs = 21
            })
        };
        var queued = valid with { Id = "queued", InstallationId = "member",
            Body = JsonSerializer.SerializeToElement(new {
                severity = "fatal", code = "fts.corrupt", component = "fts", durationMs = 0
            })
        };
        using var ring = store.OpenBuffers();
        foreach (var rejected in new[] {
            Cases.Log("old-format"),
            valid with { InstallationId = "outside" },
            valid with { Version = 3 },
            valid with { Body = JsonSerializer.SerializeToElement(new {
                severity = "warn", code = "database.integrity", component = "database", durationMs = 1
            }) },
            valid with { Body = JsonSerializer.SerializeToElement(new {
                severity = "error", code = "arbitrary.detail", component = "database", durationMs = 1
            }) },
            valid with { Body = JsonSerializer.SerializeToElement(new {
                severity = "fatal", code = "database.integrity", component = "database",
                durationMs = 1, message = "a local detail"
            }) }
        })
        {
            Reject(() => store.Write([queued, rejected]));
            Reject(() => ring.TryEnqueueBatch([queued, rejected]));
            Check(store.Count() == 0 && !ring.FlushOne(true));
        }

        store.Write([valid, valid]);
        Reject(() => store.Write([valid with { OperationId = "other" }]));
        var late = valid with { Id = "late", InstallationId = "global", ExpiresAt = Cases.Epoch + 100 };
        Check(ring.TryEnqueueBatch([valid, queued, late]));
        Check(ring.FlushOne(true));
        store.Write([queued, late]);
        Check(store.Count() == 3 && store.Db.Value("SELECT count(*) FROM logs") == "2");
        Check(store.Db.Value("SELECT component FROM logs WHERE event_id='queued'") == "fts");
        Check(store.Db.Value("SELECT outcome FROM events WHERE id='late'") == "expired");
        Check(store.Db.Value("SELECT count(*) FROM buffer_timeouts") == "1");
        var timedOut = DataStore.Decode(store.Db.Value("SELECT payload FROM buffer_timeouts")!);
        Check(timedOut.Version == 2 && timedOut.Id == late.Id && timedOut.Body.EnumerateObject().Count() == 4);
        Console.WriteLine("PASS global v2 indicators, rejection of extra details, direct and queue replay, expired events");
    }

    private static string Legacy(string path)
    {
        using var store = new DataStore(path, "team");
        store.Write([Cases.Log("before")]);
        Check(store.Db.Value("PRAGMA user_version") == "2");
        return store.StoreId;
    }

    private static void Upgrade(string root)
    {
        string path = Path.Combine(root, "upgrade");
        string id = Legacy(path), initial = Digest(Primary(path));
        Reject(() => Execute("create", path, Team));
        Reject(() => Execute("repair", path, Team));
        Reject(() => Execute("update", path, Team with { Id = "other" }));
        Check(Digest(Primary(path)) == initial);
        foreach (string phase in new[] { "after-retire", "after-publish" })
        {
            bool reached = false;
            Fault = step =>
            {
                if (step != phase) return;
                reached = true;
                throw new IOException("Injected interruption.");
            };
            try { Reject(() => Execute("update", path, Team)); }
            finally { Fault = null; }
            Check(reached && Digest(Primary(path)) == initial);
            Check(!Path.Exists(Path.Combine(path, "buffers")));
        }
        Check(Execute("update", path, Team).StartsWith("Applied update"));
        Check(Directory.GetFiles(Path.Combine(path, "buffers")).Length == 3);
        using (var db = Sql.Open(Primary(path), false))
            db.Exec("DROP INDEX managed_events_time");
        Reject(() => Execute("check", path, Team));
        Reject(() => Execute("update", path, Team));
        Check(Execute("repair", path, Team).StartsWith("Applied repair"));
        using (var current = DataStore.OpenManaged(path, Team))
            Check(current.StoreId == id && current.Db.Value("SELECT id FROM events") == "before");

        string buffered = Path.Combine(root, "legacy-buffered");
        using (var legacy = new DataStore(buffered, "team"))
        using (var queue = new WriteRing(legacy, 3, 128, 1048576, TimeSpan.FromSeconds(5)))
            Check(queue.TryEnqueue(Cases.Log("legacy-queue")));
        Check(Execute("update", buffered, Team).StartsWith("Applied update"));
        using (var current = DataStore.OpenManaged(buffered, Team))
        using (var queue = current.OpenBuffers())
            Check(queue.FlushOne(true) && current.Db.Value("SELECT id FROM events") == "legacy-queue");
        Console.WriteLine("PASS v2 direct and buffered to v3, owner, data, queue, index repair and rollback");
    }

    private static void Interrupt(string root, string phase)
    {
        string path = Path.Combine(root, phase);
        string id = Legacy(path), initial = Digest(Primary(path));
        var start = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false, CreateNoWindow = true };
        if (Path.GetFileNameWithoutExtension(start.FileName).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
            start.ArgumentList.Add(typeof(InstanceCases).Assembly.Location);
        foreach (string arg in new[] { "instance-child", root, phase }) start.ArgumentList.Add(arg);
        using var child = Process.Start(start)!;
        Check(child.WaitForExit(30000) && child.ExitCode == 73);
        Reject(() => Execute("create", path, Team));
        Reject(() => Execute("recover", path, Team with { Id = "other" }));
        Reject(() => Execute("recover", path, Team with { Scopes = [new("team", "docs", root)] }));
        Check(Execute("recover", path, Team).StartsWith("Recovered"));
        if (phase == "after-retire")
        {
            Check(Digest(Primary(path)) == initial);
            Execute("update", path, Team);
        }
        Reject(() => Execute("recover", path, Team));
        using var store = DataStore.OpenManaged(path, Team);
        Check(store.StoreId == id && store.Db.Value("SELECT id FROM events") == "before");
    }

    internal static void Child(string root, string phase)
    {
        var scratch = new DirectoryInfo(root);
        if (scratch.Parent?.FullName != Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.GetTempPath())) ||
            !scratch.Name.StartsWith("vaw-data-", StringComparison.Ordinal) ||
            phase is not ("after-retire" or "after-publish")) throw new InvalidOperationException();
        Fault = step => { if (phase == step) Environment.Exit(73); };
        Execute("update", Path.Combine(scratch.FullName, phase), Team);
        throw new InvalidOperationException("The child did not reach the requested interruption point.");
    }
}
