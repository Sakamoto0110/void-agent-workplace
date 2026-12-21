using System.Diagnostics;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

internal static class Cases
{
    internal const long Epoch = 1_700_000_000_000;
    private static readonly JsonElement Body = JsonSerializer.SerializeToElement(
        new { severity = "info", code = "work.completed", durationMs = 123 });
    internal static Envelope Log(string id) => new(id, "team", "op-1", "log", Epoch, Body);
    private sealed class Clock : TimeProvider
    {
        internal long Time = Epoch;
        public override DateTimeOffset GetUtcNow() => DateTimeOffset.FromUnixTimeMilliseconds(Time);
    }
    private static void Check(bool condition, [System.Runtime.CompilerServices.CallerArgumentExpression(nameof(condition))] string? label = null)
    {
        if (!condition) throw new InvalidOperationException(label);
    }
    private static void Reject(Action run)
    {
        try { run(); }
        catch (Exception e) when (e is InvalidDataException or SqliteException or JsonException) { return; }
        throw new Exception("Expected rejection.");
    }
    private static SqliteConnection Reader(string file)
    {
        var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = file, Mode = SqliteOpenMode.ReadOnly, Pooling = false, DefaultTimeout = 5
        }.ToString());
        db.Open();
        return db;
    }
    private static string? Observe(string root, int slot, string query)
    {
        using var read = Reader(Path.Combine(root, "buffers", $"b{slot}.sqlite"));
        return read.Value(query);
    }

    internal static async Task Run(string root)
    {
        foreach (var test in new Action<Action<Envelope>, SqliteConnection, string>[] {
            (send, db, _) => DomainCases.Run(send, db), TelemetryCases.Run })
        {
            string folder = Path.Combine(root, Guid.NewGuid().ToString("N"));
            using var target = new DataStore(folder);
            using var read = Reader(Path.Combine(folder, "main.sqlite"));
            test(item => target.Write([item]), read, folder);
        }
        Console.WriteLine("PASS typed domains, versioned definitions, validation attempts, catalogs and usage replay");
        Rotation(Path.Combine(root, "rotation"));
        Expiration(Path.Combine(root, "aging"));
        GatewayBatch(Path.Combine(root, "gateway"));
        await Simultaneous(Path.Combine(root, "simultaneous"));
        await Interruptions(root);
        await Traffic(Path.Combine(root, "traffic"));
        Safety(root);
        EvolutionCases.Run(root);
        CatalogCases.Run(root);
        Console.WriteLine("PASS source-driven catalogs, update, removal, rollback and validation history");
        InspectionCases.Run(root);
        RecoveryCases.Run(root);
        PassageCases.Run();
        IndexCases.Run(root);
        QueryCases.Run(root);
        ContextCases.Run(root);
        Console.WriteLine("PASS passages, incremental index, access, exact declarations and ranked search");
        BrowserCases.Run(root);
        Console.WriteLine("PASS scoped inspection, usage reconciliation and filtered export");
    }

    private static void GatewayBatch(string root)
    {
        // Fail the second INSERT, after the first 128 rows reached SQLite.
        // A single NekoLib transaction must cover every chunk and the segment cursor.
        var rows = Enumerable.Range(0, 129).Select(i => Log($"entry-{i}")).ToArray();
        using (var store = new DataStore(root, "team"))
        using (var ring = new WriteRing(store, 3, rows.Length, 262144, TimeSpan.FromMinutes(1)))
        {
            var slot = ring.Connections.First();
            slot.Exec("""
                CREATE TRIGGER reject_last BEFORE INSERT ON queue
                WHEN json_extract(NEW.payload,'$.id')='entry-128'
                BEGIN SELECT RAISE(ABORT,'Injected second chunk error'); END;
                """);
            Reject(() => ring.TryEnqueueBatch(rows));
            Check(slot.Value("SELECT count(*) FROM queue") == "0");
            Check(slot.Value("SELECT generation+items+bytes FROM segment") == "0");
            slot.Exec("DROP TRIGGER reject_last");
            Check(ring.TryEnqueueBatch(rows));
            store.Db.Exec("ALTER TABLE logs ADD COLUMN origin TEXT NOT NULL DEFAULT 'existing'");
            store.Db.Exec("""
                CREATE TRIGGER reject_projection BEFORE INSERT ON logs
                WHEN NEW.event_id='entry-128'
                BEGIN SELECT RAISE(ABORT,'Injected projection error'); END;
                """);
            Reject(() => ring.FlushOne());
            Check(store.Count() == 0 && store.Db.Value("SELECT count(*) FROM logs") == "0");
            Check(slot.Value("SELECT count(*) FROM queue") == "129");
            store.Db.Exec("DROP TRIGGER reject_projection");
        }
        using var reopened = new DataStore(root, "team");
        using var restarted = new WriteRing(reopened, 3, rows.Length, 262144, TimeSpan.FromMinutes(1));
        Check(restarted.FlushOne() && !restarted.FlushOne() && reopened.Count() == 129);
        Check(reopened.Db.Value("SELECT count(*) FROM logs WHERE origin='existing'") == "129");
        Console.WriteLine("PASS NekoLib atomic multi-command batch, rollback, pending payloads after an additive column and restart");
    }

    private static void Rotation(string root)
    {
        using var store = new DataStore(root, "team");
        using var ring = new WriteRing(store, 3, 2, 4096, TimeSpan.FromMinutes(1));
        bool Contains(int slot, string ids) =>
            Observe(root, slot, "SELECT group_concat(json_extract(payload,'$.id')) FROM queue ORDER BY rowid") == ids;
        Check(ring.TryEnqueue(Log("a")) && !ring.FlushOne());
        Check(ring.TryEnqueue(Log("b")) && ring.TryEnqueue(Log("c")));
        Check(Contains(1, "a,b") && Contains(2, "c") && ring.FlushOne());
        Check(ring.TryEnqueue(Log("d")) && Contains(2, "c,d"));
        Check(ring.TryEnqueueBatch([Log("e"), Log("f")]) && Contains(3, "e,f"));
        Check(ring.TryEnqueueBatch([Log("g"), Log("h")]) && Contains(1, "g,h"));
        Check(!ring.TryEnqueue(Log("i")) && Contains(2, "c,d"));
        Check(ring.FlushOne() && ring.TryEnqueue(Log("i")) && Contains(2, "i"));
        while (ring.FlushOne(true)) { }
        Check(store.Db.Value("SELECT group_concat(id,'') FROM (SELECT id FROM events ORDER BY rowid)") == "abcdefghi");
        Reject(() => ring.TryEnqueue(Log("j") with { InstallationId = "another" }));
        Reject(() => ring.TryEnqueue(Log("k") with { Kind = "custom-sql" }));
        Reject(() => ring.TryEnqueue(Log("l") with { Version = 2 }));
        Reject(() => store.Write([Log("new"), Log("a") with { OperationId = "other" }]));
        Check(store.Count() == 9);
        Console.WriteLine("PASS FIFO rotation, wrap, backpressure, installation boundary and conflicting replay rollback");
    }

    private static void Expiration(string root)
    {
        var clock = new Clock();
        using var store = new DataStore(root, "team", clock);
        var late = Log("deadline") with { ExpiresAt = Epoch + 40 };
        using var ring = new WriteRing(store, 3, 10, 4096, TimeSpan.FromMilliseconds(100));
        Check(ring.TryEnqueueBatch([Log("first"), late]));
        clock.Time += 99;
        Check(ring.TryEnqueue(Log("last")) && !ring.FlushOne());
        clock.Time++;
        Check(ring.FlushOne());
        store.Write([late]);
        Check(store.Count() == 3 && store.Db.Value("SELECT count(*) FROM logs") == "2");
        Check(store.Db.Value("SELECT count(*) FROM buffer_timeouts") == "1");
        Check(store.Db.Value("SELECT payload FROM buffer_timeouts") == store.Encode(late));
        Check(store.Db.Value("SELECT cancelled_at FROM buffer_timeouts") == clock.Time.ToString());
        string path = Path.Combine(root, "byte-limit");
        using var bytes = new DataStore(path);
        int length = Encoding.UTF8.GetByteCount(bytes.Encode(Log("x")));
        using var single = new WriteRing(bytes, 1, 20, length, TimeSpan.FromMinutes(1));
        Reject(() => single.TryEnqueue(Log("xx")));
        Check(single.TryEnqueue(Log("x")) && !single.TryEnqueue(Log("y")) && single.FlushOne());
        Check(single.TryEnqueue(Log("y")) && single.FlushOne() && bytes.Count() == 2);
        Console.WriteLine("PASS byte limit, one slot, partial batch age, two live entries and one expired entry");
    }

    private static async Task Simultaneous(string root)
    {
        using var store = new DataStore(root);
        using var ring = new WriteRing(store, 3, 1, 4096, TimeSpan.FromSeconds(5));
        using var entered = new ManualResetEventSlim();
        using var finish = new ManualResetEventSlim();
        Check(ring.TryEnqueue(Log("first")));
        ring.Fault = phase =>
        {
            if (phase != "before-apply") return;
            entered.Set();
            Check(finish.Wait(TimeSpan.FromSeconds(7)));
        };
        var drain = Task.Run(() => ring.FlushOne());
        try
        {
            Check(entered.Wait(TimeSpan.FromSeconds(5)));
            Check(ring.TryEnqueue(Log("second")) && store.Count() == 0);
        }
        finally { finish.Set(); }
        Check(await drain && ring.FlushOne() && store.Count() == 2);
        Console.WriteLine("PASS ingress during a stalled flush");
    }

    internal static Process Start(string dir, string mode)
    {
        var info = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false, CreateNoWindow = true };
        if (Path.GetFileNameWithoutExtension(info.FileName).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
            info.ArgumentList.Add(typeof(Cases).Assembly.Location);
        foreach (var arg in new[] { "child", dir, mode }) info.ArgumentList.Add(arg);
        return Process.Start(info)!;
    }

    internal static void Child(string root, string mode)
    {
        using var store = new DataStore(root, "team");
        using var ring = new WriteRing(store, 3, 8, 8192, TimeSpan.FromMilliseconds(100));
        if (mode is "alpha" or "beta")
        {
            var timer = Stopwatch.StartNew();
            for (int i = 0; i < 96; i++)
                while (!ring.TryEnqueue(Log(mode + "-" + i)))
                {
                    Check(timer.Elapsed < TimeSpan.FromSeconds(20));
                    Thread.Sleep(1);
                }
            return;
        }
        ring.Fault = phase => { if (phase == mode) Environment.Exit(73); };
        ring.TryEnqueueBatch([Log("first"), Log("second")]);
        ring.FlushOne(true);
        throw new Exception("Failpoint was not reached.");
    }

    private static async Task Interruptions(string root)
    {
        foreach (var point in new[] { "before-enqueue-commit", "before-apply", "after-apply", "before-release" })
        {
            string directory = Path.Combine(root, point);
            using var child = Start(directory, point);
            await child.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(15));
            Check(child.ExitCode == 73);
            using var store = new DataStore(directory, "team");
            using var ring = new WriteRing(store, 3, 8, 8192, TimeSpan.FromMilliseconds(100));
            if (point == "before-enqueue-commit") Check(store.Count() == 0 && !ring.FlushOne(true));
            else
            {
                Check(store.Count() == (point == "before-apply" ? 0 : 2));
                Check(ring.FlushOne(true) && !ring.FlushOne(true) && store.Count() == 2);
                Check(store.Db.Value("SELECT count(*) FROM logs") == "2");
                Check(ring.TryEnqueue(Log("third")));
                Check(Observe(directory, 2, "SELECT count(*) FROM queue") == "1");
            }
            Check(store.Db.Value("PRAGMA integrity_check") == "ok");
        }
        Console.WriteLine("PASS four real process exits and restart without loss or duplicate projection");
    }

    private static async Task Traffic(string root)
    {
        using var store = new DataStore(root, "team");
        using var ring = new WriteRing(store, 3, 8, 8192, TimeSpan.FromMilliseconds(100));
        using var reader = Reader(Path.Combine(root, "main.sqlite"));
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(25));
        using var first = Start(root, "alpha");
        using var second = Start(root, "beta");
        var running = Task.Run(() => ring.RunAsync(TimeSpan.FromMilliseconds(8), timeout.Token));
        long last = 0;
        int observations = 0;
        while (last < 192)
        {
            if (running.IsCompleted) await running;
            await Task.Delay(5, timeout.Token);
            long seen = long.Parse(reader.Value("SELECT count(*) FROM logs")!);
            Check(seen >= last);
            last = seen;
            observations++;
        }
        await Task.WhenAll(first.WaitForExitAsync(timeout.Token), second.WaitForExitAsync(timeout.Token));
        Check(first.ExitCode == 0 && second.ExitCode == 0);
        Check(ring.TryEnqueue(Log("idle")));
        while (reader.Value("SELECT count(*) FROM logs") != "193") await Task.Delay(10, timeout.Token);
        timeout.Cancel();
        try { await running; } catch (OperationCanceledException) when (timeout.IsCancellationRequested) { }
        Check(store.Count() == 193 && !ring.FlushOne(true) && observations > 1);
        Console.WriteLine("PASS two producer processes, concurrent reader, timer and final idle operation");
    }

    private static void Safety(string root)
    {
        string path = Path.Combine(root, "safety");
        using (var store = new DataStore(path, "team"))
        using (var ring = new WriteRing(store, 3, 8, 4096, TimeSpan.FromSeconds(1)))
            Check(ring.TryEnqueue(Log("keep")));
        Reject(() => { using var other = new DataStore(path, "other"); });
        using var reopened = new DataStore(path, "team");
        Reject(() => { using var wrong = new WriteRing(reopened, 5, 8, 4096, TimeSpan.FromSeconds(1)); });
        string file = Path.Combine(path, "buffers", "b1.sqlite");
        File.Move(file, file + ".offline");
        Reject(() => { using var missing = new WriteRing(reopened, 3, 8, 4096, TimeSpan.FromSeconds(1)); });
        Check(!File.Exists(file));
        File.Move(file + ".offline", file);
        using var restored = new WriteRing(reopened, 3, 8, 4096, TimeSpan.FromSeconds(1));
        Check(restored.FlushOne(true) && reopened.Count() == 1);
        Console.WriteLine("PASS missing slot, owner mismatch and pool resizing refused");
    }
}
