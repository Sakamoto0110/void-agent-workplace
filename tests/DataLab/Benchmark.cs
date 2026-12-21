using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace Vaw.Data;

public static class Benchmark
{
    private const int Rounds = 3, PairedRounds = 7, BatchSize = 32, MaxBytes = 256 * 1024;
    private const string Io = "Windows GetProcessIoCounters process deltas. Physical disk traffic is unmeasured.";
    private const string Latency = "Per input call excluding drains. Total and I/O include drains and a final FULL checkpoint per file.";
    private enum Input { DirectCommit, MemoryAppend, RingEnqueue, RingEnqueueBatch }
    private sealed record Case(Input Input, int Slots = 0);
    private sealed record Sample(ulong WriteBytes, ulong WriteOps, ulong ReadBytes, ulong ReadOps,
        long FootprintBytes, long AllocatedBytes, ulong BeforeCheckpointBytes, double BeforeCheckpointMs,
        double TotalMs, double P50Us, double P95Us);

    private static Envelope[] Events()
    {
        var body = JsonSerializer.SerializeToElement(new { severity = "info", code = "work.completed", durationMs = 123 });
        // Include a partial batch and wrap even the largest ring several times.
        return Enumerable.Range(0, 513).Select(i => new Envelope(
            $"event-{i:D4}", "team", $"op-{i:D4}", "log", 1_700_000_000_000L + i, body)).ToArray();
    }

    public static void Run(string tempDir)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The I/O benchmark requires Windows process counters.");

        Case[] cases = [
            new(Input.DirectCommit), new(Input.MemoryAppend),
            new(Input.RingEnqueue, 1), new(Input.RingEnqueue, 3), new(Input.RingEnqueue, 5),
            new(Input.RingEnqueueBatch, 1), new(Input.RingEnqueueBatch, 3), new(Input.RingEnqueueBatch, 5)
        ];
        var events = Events();
        var root = Path.Combine(tempDir, $"io-{Guid.NewGuid():N}");
        var samples = cases.ToDictionary(c => c, _ => new List<Sample>());
        foreach (var c in cases)
            Measure(Path.Combine(root, $"warm-{c.Input}-{c.Slots}"), c, events[..(BatchSize + 1)]);

        for (int round = 0; round < Rounds; round++)
        for (int i = 0; i < cases.Length; i++)
        {
            var c = cases[(i + 3 * round) % cases.Length];
            samples[c].Add(Measure(Path.Combine(root, $"{round}-{c.Input}-{c.Slots}"), c, events));
        }

        Console.WriteLine(JsonSerializer.Serialize(new
        {
            benchmark = "single-thread SQLite writes",
            io = Io,
            footprint = "open database directory file lengths including WAL and SHM",
            latency = Latency,
            events = events.Length, batchSize = BatchSize, maxBytesPerSlot = MaxBytes, medianOf = Rounds,
            results = cases.Select(c =>
            {
                var median = Medians(samples[c]);
                return new
                {
                    input = c.Input.ToString(), slots = c.Slots,
                    maxEventsPerCall = c.Input == Input.RingEnqueueBatch ? BatchSize : 1,
                    median.WriteBytes, median.WriteOps, median.BeforeCheckpointBytes, median.BeforeCheckpointMs,
                    median.ReadBytes, median.FootprintBytes, median.TotalMs, median.P50Us, median.P95Us
                };
            })
        }, JsonSerializerOptions.Web));
    }

    public static void Compare(string tempDir)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The I/O benchmark requires Windows process counters.");

        Case[] cases = [
            new(Input.MemoryAppend), new(Input.RingEnqueueBatch, 3),
            new(Input.RingEnqueueBatch, 5), new(Input.DirectCommit)
        ];
        var events = Events();
        var individual = events[..129];
        var warmup = events[..(BatchSize + 1)];
        var root = Path.Combine(tempDir, $"paired-{Guid.NewGuid():N}");
        var samples = cases.ToDictionary(c => c, _ => (Direct: new Sample[PairedRounds], Gateway: new Sample[PairedRounds]));

        // Rotate case order and alternate the first writer for each case independently.
        for (int round = -1; round < PairedRounds; round++)
        for (int i = 0; i < cases.Length; i++)
        {
            int position = (i + round + 1) % cases.Length;
            var c = cases[position];
            var batch = round < 0 ? warmup : c.Input == Input.DirectCommit ? individual : events;
            for (int pass = 0; pass < 2; pass++)
            {
                bool direct = ((round + position + pass) & 1) == 0;
                var sample = Measure(Path.Combine(root, $"{round}-{position}-{pass}"), c, batch, direct);
                if (round >= 0) (direct ? samples[c].Direct : samples[c].Gateway)[round] = sample;
            }
        }

        Console.WriteLine(JsonSerializer.Serialize(new
        {
            benchmark = "Paired DataLab SQLite writes",
            direct = typeof(Microsoft.Data.Sqlite.SqliteConnection).Assembly.GetName().ToString(),
            gateway = typeof(NekoLib.Data.DbSession).Assembly.GetName().ToString(),
            io = Io, latency = Latency, allocations = "Process-wide managed bytes during writes, drains and checkpoints.",
            batchSize = BatchSize, maxBytesPerSlot = MaxBytes, warmupEventsPerWriter = warmup.Length, medianOf = PairedRounds,
            results = cases.Select((c, position) =>
            {
                var (direct, gateway) = samples[c];
                return new
                {
                    input = c.Input.ToString(), slots = c.Slots,
                    events = c.Input == Input.DirectCommit ? individual.Length : events.Length,
                    maxEventsPerCall = c.Input == Input.RingEnqueueBatch ? BatchSize : 1,
                    direct = Medians(direct), gateway = Medians(gateway),
                    pairedTotalMs = Enumerable.Range(0, PairedRounds).Select(round => new
                    {
                        first = ((round + position) & 1) == 0 ? "direct" : "gateway",
                        direct = direct[round].TotalMs, gateway = gateway[round].TotalMs
                    })
                };
            })
        }, JsonSerializerOptions.Web));
    }

    private static Sample Medians(IReadOnlyList<Sample> samples)
    {
        T Median<T>(Func<Sample, T> metric) => samples.Select(metric).Order().ElementAt(samples.Count / 2);
        return new Sample(Median(s => s.WriteBytes), Median(s => s.WriteOps), Median(s => s.ReadBytes),
            Median(s => s.ReadOps), Median(s => s.FootprintBytes), Median(s => s.AllocatedBytes),
            Median(s => s.BeforeCheckpointBytes), Median(s => s.BeforeCheckpointMs), Median(s => s.TotalMs),
            Median(s => s.P50Us), Median(s => s.P95Us));
    }

    private static Sample Measure(string directory, Case c, Envelope[] events, bool direct = false)
    {
        Directory.CreateDirectory(directory);
        using var store = direct ? new DataStore(directory, null, null, static db => new DirectSession(db))
            : new DataStore(directory);
        using var ring = c.Slots == 0 ? null : new WriteRing(store, c.Slots, BatchSize, MaxBytes, TimeSpan.FromSeconds(20));
        var batches = events.Chunk(BatchSize).ToArray();
        var pending = new List<Envelope>(BatchSize);
        var ticks = new long[c.Input == Input.RingEnqueueBatch ? batches.Length : events.Length];
        int index = 0;
        using var process = Process.GetCurrentProcess();
        var handle = process.Handle;

        // Keep initialization, validation, file enumeration and output outside the measured interval.
        long allocated = GC.GetTotalAllocatedBytes(precise: true);
        var before = ReadCounters(handle);
        long start = Stopwatch.GetTimestamp();
        foreach (var batch in batches)
        {
            if (c.Input == Input.RingEnqueueBatch)
            {
                long sent = Stopwatch.GetTimestamp();
                if (!ring!.TryEnqueueBatch(batch))
                    throw new InvalidOperationException("Batch rejected by the ring.");
                ticks[index++] = Stopwatch.GetTimestamp() - sent;
            }
            else
            {
                foreach (var item in batch)
                {
                    long sent = Stopwatch.GetTimestamp();
                    if (ring != null)
                    {
                        if (!ring.TryEnqueue(item))
                            throw new InvalidOperationException("Event rejected by the ring.");
                    }
                    else if (c.Input == Input.MemoryAppend)
                        pending.Add(item);
                    else
                        store.Write([item]);
                    ticks[index++] = Stopwatch.GetTimestamp() - sent;
                }
            }

            if (ring != null && !ring.FlushOne(force: batch.Length < BatchSize))
                throw new InvalidOperationException("Ring failed to drain a batch.");
            if (pending.Count > 0)
            {
                store.Write(pending);
                pending.Clear();
            }
        }
        double beforeCheckpointMs = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
        ulong beforeCheckpoint = ReadCounters(handle).WriteBytes - before.WriteBytes;
        foreach (var db in (ring?.Connections ?? []).Append(store.Db))
        {
            using var checkpoint = db.Cmd("PRAGMA wal_checkpoint(FULL)");
            using var result = checkpoint.ExecuteReader();
            if (!result.Read() || result.GetInt32(0) != 0 || result.GetInt32(1) != result.GetInt32(2))
                throw new InvalidOperationException("Checkpoint incomplete.");
        }
        var elapsed = Stopwatch.GetElapsedTime(start);
        var after = ReadCounters(handle);
        allocated = GC.GetTotalAllocatedBytes(precise: true) - allocated;

        var footprint = new DirectoryInfo(directory).EnumerateFiles("*", SearchOption.AllDirectories).Sum(f => f.Length);
        if (ring?.FlushOne(force: true) == true || store.Count() != events.Length ||
            !events.Select(e => e.Id).ToHashSet(StringComparer.Ordinal).SetEquals(store.EventIds()))
            throw new InvalidOperationException($"Unexpected pending, missing or duplicate events in {c}.");
        using var query = store.Db.Cmd("SELECT event_id, severity, code, duration_ms FROM logs ORDER BY event_id");
        using var logs = query.ExecuteReader();
        foreach (var item in events)
            if (!logs.Read() || logs.GetString(0) != item.Id || logs.GetString(1) != item.Body.GetProperty("severity").GetString() ||
                logs.GetString(2) != item.Body.GetProperty("code").GetString() || logs.GetInt64(3) != item.Body.GetProperty("durationMs").GetInt64())
                throw new InvalidDataException($"Missing or incorrect log projection for {item.Id} in {c}.");
        if (logs.Read()) throw new InvalidDataException($"Unexpected extra log projection in {c}.");

        Array.Sort(ticks);
        double Percentile(int p) => Math.Round(ticks[(p * ticks.Length - 1) / 100] * 1e6 / Stopwatch.Frequency, 3);
        return new Sample(after.WriteBytes - before.WriteBytes, after.WriteOps - before.WriteOps,
            after.ReadBytes - before.ReadBytes, after.ReadOps - before.ReadOps, footprint, allocated,
            beforeCheckpoint, Math.Round(beforeCheckpointMs, 3),
            Math.Round(elapsed.TotalMilliseconds, 3),
            Percentile(50), Percentile(95));
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IoCounters
    {
        public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetProcessIoCounters(nint process, out IoCounters counters);

    private static IoCounters ReadCounters(nint handle) => GetProcessIoCounters(handle, out var counters)
        ? counters : throw new Win32Exception(Marshal.GetLastWin32Error());
}
