using System.Diagnostics;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using NekoLib.Data;
using NekoLib.Data.Connection;
using NekoLib.Data.Gateway;
using NekoLib.Data.Query;

namespace Vaw.Data;

public static class GatewayMicro
{
    private const int Batch = 32, Events = Batch * 256, Warmups = 8, Rounds = 10;
    private readonly record struct Row(string Id, string Code, int Ms);
    private readonly record struct Names(string Id, string Code, string Ms);
    private readonly record struct Sample(double ElapsedMs, long Allocated);

    public static void Run()
    {
        var rows = Enumerable.Range(0, Events)
            .Select(i => new Row($"event-{i:D5}", i % 2 == 0 ? "started" : "completed", i % 1001)).ToArray();
        Console.WriteLine(JsonSerializer.Serialize(new
        {
            benchmark = "SQLite :memory: inserts, NekoLib.Data vs Microsoft.Data.Sqlite",
            timed = "Transactions, commands, binding (including gateway dictionaries), execution. Process-wide managed allocations.",
            events = Events, rowsPerCommit = Batch, commits = Events / Batch, warmups = Warmups, medianOf = Rounds,
            results = new[] { Compare(rows, 1), Compare(rows, Batch) }
        }));
    }

    private static object Compare(Row[] rows, int width)
    {
        var names = Enumerable.Range(0, width).Select(i => new Names($"@id{i}", $"@code{i}", $"@ms{i}")).ToArray();
        var sql = "INSERT INTO logs(id, code, duration_ms) VALUES " +
            string.Join(", ", names.Select(n => $"({n.Id}, {n.Code}, {n.Ms})"));
        var direct = new Sample[Rounds];
        var neko = new Sample[Rounds];
        for (int round = -Warmups; round < Rounds; round++)
        for (int pass = 0; pass < 2; pass++)
        {
            bool useGateway = ((round + pass) & 1) != 0;
            var sample = Measure(rows, names, sql, useGateway);
            if (round >= 0) (useGateway ? neko : direct)[round] = sample;
        }

        static double Median(IEnumerable<double> values)
        {
            var sorted = values.Order().ToArray();
            return (sorted[(Rounds - 1) / 2] + sorted[Rounds / 2]) / 2;
        }

        static object Summary(double ms, double bytes) => new
        {
            totalMs = Math.Round(ms, 3), usPerEvent = Math.Round(ms * 1000 / Events, 3),
            bytesPerEvent = Math.Round(bytes / Events, 2)
        };
        double directMs = Median(direct.Select(s => s.ElapsedMs)), nekoMs = Median(neko.Select(s => s.ElapsedMs));
        double directBytes = Median(direct.Select(s => (double)s.Allocated)), nekoBytes = Median(neko.Select(s => (double)s.Allocated));
        return new
        {
            rowsPerCommand = width, commands = Events / width,
            direct = Summary(directMs, directBytes), gateway = Summary(nekoMs, nekoBytes),
            gatewayTimeOverheadPct = Math.Round((nekoMs / directMs - 1) * 100, 2),
            gatewayExtraBytesPerEvent = Math.Round((nekoBytes - directBytes) / Events, 2)
        };
    }

    private static Sample Measure(Row[] rows, Names[] names, string sql, bool useGateway)
    {
        // Both paths start on a fresh open connection. Only the gateway path uses the session during timing.
        using var factory = new DbConnectionAbstractFactory<SqliteConnection>("Data Source=:memory:;Pooling=False");
        using var context = new QueryExecutionContext(factory, new SqliteQueryTranslator());
        var gateway = new DatabaseGateway(context);
        using var session = gateway.OpenSessionAsync().GetAwaiter().GetResult();
        var db = (SqliteConnection)session.Connection;
        using (var ddl = db.CreateCommand())
        {
            ddl.CommandText = "CREATE TABLE logs(id TEXT PRIMARY KEY, code TEXT NOT NULL, duration_ms INTEGER NOT NULL) STRICT";
            ddl.ExecuteNonQuery();
        }

        int affected = 0;
        long before = GC.GetTotalAllocatedBytes(precise: true);
        long start = Stopwatch.GetTimestamp();
        for (int batch = 0; batch < Events; batch += Batch)
        {
            if (useGateway) session.BeginTransaction();
            using var tx = useGateway ? null : db.BeginTransaction();
            for (int offset = batch; offset < batch + Batch; offset += names.Length)
            {
                if (useGateway)
                {
                    var parameters = new Dictionary<string, object?>(3 * names.Length);
                    for (int i = 0; i < names.Length; i++)
                    {
                        parameters.Add(names[i].Id, rows[offset + i].Id);
                        parameters.Add(names[i].Code, rows[offset + i].Code);
                        parameters.Add(names[i].Ms, rows[offset + i].Ms);
                    }
                    affected += gateway.Insert(sql, parameters, session).GetAwaiter().GetResult();
                }
                else
                {
                    using var cmd = db.CreateCommand();
                    cmd.Transaction = tx;
                    cmd.CommandText = sql;
                    for (int i = 0; i < names.Length; i++)
                    {
                        cmd.Parameters.AddWithValue(names[i].Id, rows[offset + i].Id);
                        cmd.Parameters.AddWithValue(names[i].Code, rows[offset + i].Code);
                        cmd.Parameters.AddWithValue(names[i].Ms, rows[offset + i].Ms);
                    }
                    affected += cmd.ExecuteNonQueryAsync().GetAwaiter().GetResult();
                }
            }
            if (useGateway) session.Commit();
            else tx!.Commit();
        }
        double elapsed = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
        long allocated = GC.GetTotalAllocatedBytes(precise: true) - before;

        using var check = db.CreateCommand();
        check.CommandText = "SELECT id, code, duration_ms FROM logs ORDER BY id";
        using var reader = check.ExecuteReader();
        foreach (var row in rows)
            if (!reader.Read() || reader.GetString(0) != row.Id || reader.GetString(1) != row.Code || reader.GetInt32(2) != row.Ms)
                throw new InvalidDataException($"Incorrect or missing event {row.Id}.");
        if (reader.Read() || affected != Events)
            throw new InvalidDataException("Unexpected stored or affected row count.");
        return new Sample(elapsed, allocated);
    }
}
