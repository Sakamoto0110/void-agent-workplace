using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public static class RecoveryCases
{
    private const string Revision = "abcd1234";
    private const string Future = """{"installationId":"team","version":99,"future":true}""";

    private static void Check(bool condition,
        [System.Runtime.CompilerServices.CallerArgumentExpression(nameof(condition))] string? label = null)
    {
        if (!condition) throw new InvalidOperationException(label);
    }

    private static void Reject(Action run)
    {
        try { run(); }
        catch (Exception e) when (e is IOException or InvalidDataException or SqliteException or JsonException) { return; }
        throw new InvalidOperationException("Unsafe recovery accepted.");
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern bool CreateHardLink(string name, string target, IntPtr reserved);

    public static void Run(string tempDir)
    {
        var root = Directory.CreateDirectory(Path.Combine(tempDir, "recovery #1")).FullName;
        string global = Path.Combine(root, "direct"), team = Path.Combine(root, "workspace");
        string legacy = Directory.CreateDirectory(Path.Combine(root, "legacy")).FullName;
        string legacyFile = Path.Combine(legacy, "main.sqlite");
        string backup = Path.Combine(root, "backup"), restored = Path.Combine(root, "restored");
        string globalFile = Path.Combine(global, "main.sqlite");
        string lastSlot = Path.Combine(team, "buffers", "b3.sqlite");
        var selected = new Dictionary<string, string> { ["global"] = global, ["team"] = team, ["legacy"] = legacy };
        void Capture() => Recovery.Backup(selected, backup, Revision);
        void Restore() => Recovery.Restore(backup, restored);
        void NoOutput()
        {
            Check(!Path.Exists(restored) && !Directory.EnumerateDirectories(root, ".vaw-recovery-*").Any());
        }

        string globalId, teamId, legacyId;
        using (var db = Sql.Open(legacyFile, true))
        using (var tx = db.BeginTransaction())
        {
            DataStore.InitializeV1(db, tx, "legacy");
            legacyId = db.Value("SELECT id FROM store_meta", tx)!;
            tx.Commit();
        }
        using (var store = new DataStore(global))
        {
            globalId = store.StoreId;
            store.Write([Cases.Log("direct")]);
        }
        Reject(Capture); // unavailable installation
        using (var crash = Cases.Start(team, "after-apply"))
            Check(crash.WaitForExit(15000) && crash.ExitCode == 73);
        Check(File.Exists(Path.Combine(team, "main.sqlite-wal")));
        Reject(Capture); // the owner must recover committed WALs first
        using (var store = new DataStore(team, "team"))
        using (var ring = new WriteRing(store, 3, 8, 8192, TimeSpan.FromMilliseconds(100)))
        {
            teamId = store.StoreId;
            Check(store.Count() == 2 && ring.TryEnqueue(Cases.Log("third")));
            var pending = ring.Connections.ElementAt(1);
            pending.Exec("""
                INSERT INTO queue(payload) VALUES($p0);
                UPDATE segment SET items=items+1,bytes=bytes+length(CAST($p0 AS BLOB));
                """, null, Future);
            Reject(Capture); // live SQLite writer
        }
        using (var busy = File.OpenRead(lastSlot)) Reject(Capture);
        string offline = Path.Combine(root, "offline");
        File.Move(lastSlot, offline);
        Reject(Capture); // the remaining two files have valid names but violate ring_config
        File.Move(offline, lastSlot);
        File.WriteAllText(lastSlot + "-journal", "leftover");
        Reject(Capture);
        File.Delete(lastSlot + "-journal");
        Check(CreateHardLink(offline, lastSlot, IntPtr.Zero));
        Reject(Capture);
        File.Delete(offline);
        void BadSource(string path, string sql)
        {
            var original = File.ReadAllBytes(path);
            using (var db = Sql.Open(path, false)) db.Exec(sql);
            Reject(Capture);
            File.WriteAllBytes(path, original);
        }
        BadSource(globalFile, "DROP TABLE logs");
        BadSource(globalFile, "PRAGMA user_version=99");
        BadSource(lastSlot, "UPDATE segment SET owner='foreign'");
        BadSource(lastSlot, "UPDATE segment SET generation=6");
        BadSource(Path.Combine(team, "buffers", "b2.sqlite"), """
            UPDATE queue SET payload=json_set(payload,'$.installationId','other');
            UPDATE segment SET bytes=(SELECT SUM(length(CAST(payload AS BLOB))) FROM queue);
            """);
        Reject(() => Recovery.Backup(new Dictionary<string, string> { ["wrong"] = team }, backup, Revision));
        Reject(() => Recovery.Backup(selected, backup, "invalid revision"));
        Reject(() => Recovery.Backup(selected, Path.Combine(global, "nested"), Revision));
        Reject(() => Recovery.Backup(selected, Path.Combine(root, "alias."), Revision));
        bool interrupted = false;
        Reject(() => Recovery.Backup(selected, backup, Revision, () =>
        {
            // Both ends of the selection must still be locked after the last copy.
            Reject(() => File.OpenRead(globalFile).Dispose());
            Reject(() => File.OpenRead(lastSlot).Dispose());
            Reject(() => File.OpenRead(legacyFile).Dispose());
            Check(!Path.Exists(backup));
            interrupted = true;
            throw new IOException("Injected interruption before manifest.");
        }));
        Check(interrupted && !Path.Exists(backup));
        NoOutput();

        Capture();
        Reject(Capture);
        Reject(() => Recovery.Restore(backup, global));
        Reject(() => Recovery.Restore(backup, Path.Combine(backup, "nested")));
        string manifestFile = Path.Combine(backup, "manifest.json");
        string manifest = File.ReadAllText(manifestFile);
        var metadata = JsonNode.Parse(manifest)!;
        Check(metadata["type"]!.GetValue<string>() == "vaw.data.recovery/1" &&
              metadata["sourceRevision"]!.GetValue<string>() == Revision &&
              metadata["complete"]!.GetValue<bool>() && metadata["omissions"]!.AsArray().Count == 0 &&
              metadata["stores"]![0]!["storeId"]!.GetValue<string>() == globalId &&
              metadata["stores"]![1]!["buffers"]!.AsArray().Count == 3 &&
              metadata["stores"]![2]!["main"]!["schemaVersion"]!.GetValue<int>() == 1);
        foreach (var edit in new Action<JsonNode>[]
        {
            doc => doc["type"] = "inspection",
            doc => doc["sourceRevision"] = "invalid revision",
            doc => doc["complete"] = false,
            doc => doc["omissions"] = new JsonArray("team"),
            doc => doc["stores"]![0]!["scope"] = "../direct",
            doc => doc["stores"]![1]!["scope"] = "GLOBAL",
            doc => doc["stores"]![0]!["storeId"] = teamId,
            doc => doc["stores"]![1]!["main"]!["schemaVersion"] = 99,
            doc => doc["stores"]![1]!["buffers"]!.AsArray().RemoveAt(2)
        })
        {
            var changed = metadata.DeepClone();
            edit(changed);
            File.WriteAllText(manifestFile, changed.ToJsonString());
            Reject(Restore);
            NoOutput();
        }
        File.WriteAllText(manifestFile, manifest);
        string extra = Path.Combine(backup, "extra");
        File.WriteAllText(extra, "unexpected");
        Reject(Restore);
        File.Delete(extra);
        string copy = Path.Combine(backup, "team", "buffers", "b3.sqlite");
        File.Move(copy, offline);
        Reject(Restore);
        File.WriteAllBytes(copy, [1, 2, 3]);
        Reject(Restore);
        File.Copy(offline, copy, true);
        using (var db = Sql.Open(copy, false)) db.Exec("UPDATE segment SET owner='foreign'");
        Reject(Restore);
        File.Move(offline, copy, true);
        string main = Path.Combine(backup, "global", "main.sqlite");
        using (var db = Sql.Open(main, false)) db.Exec("UPDATE logs SET duration_ms=456");
        Reject(Restore); // still a valid database with the right owner and schema, wrong hash
        File.Copy(globalFile, main, true);
        NoOutput();

        Restore();
        Reject(Restore);
        foreach (var (scope, source) in selected)
        {
            var target = Path.Combine(restored, scope);
            foreach (var file in Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories))
                Check(File.ReadAllBytes(file).SequenceEqual(File.ReadAllBytes(Path.Combine(target, Path.GetRelativePath(source, file)))));
        }
        using (var direct = new DataStore(Path.Combine(restored, "global")))
            Check(direct.StoreId == globalId && direct.EventIds().SequenceEqual(["direct"]));
        using (var old = Sql.Open(Path.Combine(restored, "legacy", "main.sqlite"), false))
            Check(old.Value("PRAGMA user_version") == "1" && old.Value("SELECT id FROM store_meta") == legacyId);
        using (var store = new DataStore(Path.Combine(restored, "team"), "team"))
        using (var ring = new WriteRing(store, 3, 8, 8192, TimeSpan.FromMilliseconds(100)))
        {
            Check(store.StoreId == teamId && store.EventIds().SequenceEqual(["first", "second"]));
            Check(ring.FlushOne(true) && store.Count() == 2); // committed before crash, still queued
            Check(ring.FlushOne(true) && !ring.FlushOne(true));
            Check(store.EventIds().SequenceEqual(["first", "second", "third"]));
            Check(store.Db.Value("SELECT count(*) FROM logs") == "3");
            Check(store.Db.Value("SELECT payload FROM quarantined_envelopes WHERE version=99") == Future);
        }
        // The same generation belongs to the same store in both valid snapshots.
        // Only their combination is impossible: generation 2 drained before 1.
        string drained = Path.Combine(root, "drained");
        Recovery.Backup(new Dictionary<string, string> { ["team"] = Path.Combine(restored, "team") }, drained, Revision);
        var after = JsonNode.Parse(File.ReadAllText(Path.Combine(drained, "manifest.json")))!;
        string newer = Path.Combine(drained, "team", "buffers", "b2.sqlite");
        string mixed = Path.Combine(root, "mixed");
        File.Copy(newer, Path.Combine(team, "buffers", "b2.sqlite"), true);
        Reject(() => Recovery.Backup(selected, mixed, Revision));
        File.Copy(newer, Path.Combine(backup, "team", "buffers", "b2.sqlite"), true);
        metadata["stores"]![1]!["buffers"]![1] = after["stores"]![0]!["buffers"]![1]!.DeepClone();
        File.WriteAllText(manifestFile, metadata.ToJsonString());
        Reject(() => Recovery.Restore(backup, mixed));
        Check(!Path.Exists(mixed) && !Directory.EnumerateDirectories(root, ".vaw-recovery-*").Any());
        Console.WriteLine("PASS cold multi-store recovery, interrupted capture, damaged inputs, FIFO consistency and isolated replay after process exit");
    }
}
