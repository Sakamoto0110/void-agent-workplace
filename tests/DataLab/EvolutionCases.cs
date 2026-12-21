using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

internal static class EvolutionCases
{
    private sealed class Clock : TimeProvider
    {
        internal int Days;
        public override DateTimeOffset GetUtcNow() => DateTimeOffset.FromUnixTimeMilliseconds(Cases.Epoch).AddDays(Days);
    }

    private static void Check(bool value, [System.Runtime.CompilerServices.CallerArgumentExpression(nameof(value))] string? test = null)
    {
        if (!value) throw new InvalidDataException(test);
    }

    private static void Reject(Action action)
    {
        try { action(); }
        catch (Exception ex) when (ex is InvalidDataException or SqliteException) { return; }
        throw new InvalidOperationException("Expected rejection.");
    }

    internal static Envelope Current(string id) => Cases.Log(id) with {
        Version = 2, Body = JsonSerializer.SerializeToElement(new {
            severity = "info", code = "work.completed", durationMs = 123, component = "bridge"
        })
    };

    internal static void Run(string root)
    {
        string dir = Directory.CreateDirectory(Path.Combine(root, "evolution")).FullName;
        string file = Path.Combine(dir, "main.sqlite");
        var clock = new Clock();
        const string original = """
            {"id":"old","installationId":"team","operationId":"op-1","kind":"log","sentAt":1700000000000,"body":{"severity":"info","code":"work.completed","durationMs":123},"version":1}
            """;
        string identity;
        using (var db = Sql.Open(file, true))
        using (var tx = db.BeginTransaction())
        {
            DataStore.InitializeV1(db, tx, "team");
            identity = db.Value("SELECT id FROM store_meta", tx)!;
            db.Exec("""
                INSERT INTO events VALUES('old','team','op-1','log',$p0,$p1,'applied',$p0);
                INSERT INTO logs VALUES('old','info','work.completed',123);
                CREATE TABLE validation_observations(dummy TEXT);
                """, tx, Cases.Epoch, Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(original))));
            tx.Commit();
        }
        Reject(() => new DataStore(dir, "team").Dispose());
        using (var db = Sql.Open(file, false))
        {
            Check(db.Value("PRAGMA user_version") == "1");
            Check(db.Value("SELECT count(*) FROM pragma_table_info('logs')") == "4");
            Check(db.Value("SELECT count(*) FROM logs") == "1");
            db.Exec("DROP TABLE validation_observations");
        }
        Reject(() => new DataStore(dir, "other").Dispose());
        using (var db = Sql.Open(file, false))
        {
            Check(db.Value("PRAGMA user_version") == "1");
            db.Exec("PRAGMA user_version=3");
        }
        Reject(() => new DataStore(dir, "team").Dispose());
        using (var db = Sql.Open(file, false))
        {
            Check(db.Value("PRAGMA user_version") == "3");
            db.Exec("PRAGMA user_version=1");
        }

        using (var store = new DataStore(dir, "team", clock))
        using (var ring = Ring(store))
        {
            Check(store.StoreId == identity && store.Db.Value("PRAGMA user_version") == "2");
            Check(store.Encode(Cases.Log("old")) == original);
            Check(store.Db.Value("SELECT component FROM logs") == "legacy");
            Reject(() => store.Write([Current("old")]));
            Reject(() => store.Write([Current("unknown") with { Version = 3 }]));
            Check(ring.TryEnqueueBatch([Cases.Log("old"), Current("new"), Cases.Log("future")]));
            var slot = ring.Connections.First();
            // A future binary might add fields that today's deserializer cannot accept.
            slot.Exec("""
                UPDATE queue SET payload=json_set(payload,'$.version',3,'$.newField',42) WHERE rowid=3;
                UPDATE segment SET bytes=(SELECT sum(length(CAST(payload AS BLOB))) FROM queue);
                """);
            ring.Fault = phase => { if (phase == "after-apply") throw new InvalidDataException("Interrupted"); };
            Reject(() => ring.FlushOne(true));
            Check(store.Count() == 2 && slot.Value("SELECT items FROM segment") == "3");
        }
        using (var store = new DataStore(dir, "team", clock))
        using (var ring = Ring(store))
        {
            Check(ring.FlushOne() && !ring.FlushOne(true));
            Check(store.Count() == 2 && store.Db.Value("SELECT component FROM logs WHERE event_id='new'") == "bridge");
            Check(store.Db.Value("SELECT count(*)=1 AND json_extract(payload,'$.newField')=42 FROM quarantined_envelopes") == "1");
            var foreign = original.Replace("team", "other").Replace("version\":1", "version\":3");
            Reject(() => store.Deliver([store.Encode(Cases.Log("before-foreign")), foreign]));
            Check(store.Count() == 2);
            var late = Cases.Log("late") with { ExpiresAt = Cases.Epoch + 1 };
            clock.Days = 1;
            store.Write([late]);
            clock.Days = 8;
            store.Write([late]);
            Check(store.Db.Value("SELECT count(*) FROM buffer_timeouts") == "1");
            clock.Days = 9;
            store.Write([late]);
            Check(store.Db.Value("SELECT count(*) FROM buffer_timeouts") == "0");
            clock.Days = 30;
            store.Write([Cases.Log("old")]);
            Check(store.Db.Value("SELECT count(*) FROM logs") == "2");
            clock.Days = 31;
            store.Write([Cases.Log("old"), late, Current("new")]);
            Check(store.Count() == 3 && store.Db.Value("SELECT count(*) FROM logs") == "0");
            Check(store.Db.Value("SELECT count(*) FROM quarantined_envelopes") == "1");
            Check(store.Db.Value("SELECT outcome FROM events WHERE id='late'") == "expired");
            Check(store.Db.Value("PRAGMA integrity_check") == "ok");
        }
        Console.WriteLine("PASS v1 migration rollback, owner and future schema, mixed queue restart, quarantine and detail retention");
    }

    private static WriteRing Ring(DataStore store) => new(store, 3, 8, 8192, TimeSpan.FromSeconds(5));
}
