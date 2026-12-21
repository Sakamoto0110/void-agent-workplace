using System.Text;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

// All payloads and their segment counters commit in the same file. The newest
// generation remains recorded after its rows drain, even if every slot is free.
public sealed class WriteRing : IDisposable
{
    private readonly DataStore store;
    private readonly int maxItems, maxBytes;
    private readonly long maxAge;
    private readonly List<IWriteSession> slots = [];
    private readonly Mutex producer, consumer;
    private int? cachedHead;
    private sealed record Segment(int Slot, long Generation, int Items, int Bytes, long Started, bool Sealed);
    internal Action<string>? Fault { get; set; }

    internal readonly record struct Generation(long Number, bool Sealed, int Items);

    internal static Generation Inspect(SqliteConnection db, SqliteTransaction? tx, string id, int i,
        int count, int maxItems, int maxBytes, string? owner)
    {
        // Preserve the queue verbatim. Delivery owns envelope version handling.
        using var query = db.Cmd("""
            SELECT generation, sealed, items FROM segment
            WHERE singleton=1 AND owner=$p0 AND slot=$p1 AND (SELECT count(*) FROM segment)=1
              AND items=(SELECT count(*) FROM queue) AND items BETWEEN 0 AND $p3
              AND bytes=(SELECT coalesce(sum(length(CAST(payload AS BLOB))),0) FROM queue)
              AND bytes BETWEEN 0 AND $p4 AND sealed IN (0,1)
              AND NOT EXISTS(SELECT 1 FROM queue WHERE length(CAST(payload AS BLOB))>65536
                  OR json_type(payload,'$.installationId') IS NOT 'text'
                  OR ($p5 IS NOT NULL AND json_extract(payload,'$.installationId') IS NOT $p5))
              AND ((generation=0 AND items=0) OR (generation>0 AND (generation-1)%$p2=slot))
              AND (items>0 OR (started=0 AND sealed=1))
            """, tx, id, i, count, maxItems, maxBytes, owner);
        using var row = query.ExecuteReader();
        if (!row.Read()) throw new InvalidDataException("Invalid buffer identity, contents or counters.");
        return new(row.GetInt64(0), row.GetBoolean(1), row.GetInt32(2));
    }

    internal static void CheckOrder(IEnumerable<Generation> generations, int count)
    {
        var active = generations.Where(g => g.Number > 0).OrderByDescending(g => g.Number).ToArray();
        if (active.Length > 0 && (active.Length != Math.Min(active[0].Number, count) ||
            active.Where((g, i) => g.Number != active[0].Number - i || (i != 0 && !g.Sealed)).Any()))
            throw new InvalidDataException("Inconsistent buffer generations.");
        // FIFO releases the oldest generation first. From newest to oldest,
        // all pending buffers must precede every drained buffer.
        if (active.SkipWhile(g => g.Items > 0).Any(g => g.Items > 0))
            throw new InvalidDataException("A newer buffer was drained before an older pending generation.");
    }

    public WriteRing(DataStore store, int slots, int maxItems, int maxBytes, TimeSpan maxAge)
    {
        if (slots is < 1 or > 32 || maxItems < 1 || maxBytes < 1 || maxAge.TotalMilliseconds < 1)
            throw new ArgumentOutOfRangeException(nameof(slots), "Invalid queue configuration.");
        this.store = store;
        this.maxItems = maxItems;
        this.maxBytes = maxBytes;
        this.maxAge = checked((long)maxAge.TotalMilliseconds);
        string key = "vaw-data-" + store.StoreId;
        producer = new Mutex(false, key + "-in");
        consumer = new Mutex(false, key + "-out");
        try
        {
            using var drain = new Lease(consumer);
            using var write = new Lease(producer);
            lock (store.Gate)
            {
                using var tx = store.Db.BeginTransaction();
                bool create = store.Db.Value("SELECT count(*) FROM ring_config", tx) == "0";
                if (create)
                    store.Db.Exec("INSERT INTO ring_config(singleton,slots,max_items,max_bytes,max_age) VALUES(1,$p0,$p1,$p2,$p3)",
                        tx, slots, maxItems, maxBytes, this.maxAge);
                else if (store.Db.Value("""
                    SELECT singleton FROM ring_config WHERE slots=$p0 AND max_items=$p1 AND max_bytes=$p2 AND max_age=$p3
                    """, tx, slots, maxItems, maxBytes, this.maxAge) == null)
                    throw new InvalidDataException("Changing a provisioned ring requires an offline transition.");
                var dir = Path.Combine(store.Folder, "buffers");
                if (create) Directory.CreateDirectory(dir);
                var generations = new List<Generation>();
                for (int i = 0; i < slots; i++)
                {
                    var path = Path.Combine(dir, $"b{i + 1}.sqlite");
                    var session = store.OpenWriter(path, create);
                    this.slots.Add(session);
                    var db = session.Db;
                    using var setup = db.BeginTransaction();
                    if (create && db.Value("SELECT count(*) FROM sqlite_master", setup) == "0")
                    {
                        db.Exec("""
                            CREATE TABLE segment(singleton INTEGER PRIMARY KEY CHECK(singleton=1),
                                owner TEXT NOT NULL, slot INTEGER NOT NULL, generation INTEGER NOT NULL,
                                items INTEGER NOT NULL, bytes INTEGER NOT NULL, started INTEGER NOT NULL,
                                sealed INTEGER NOT NULL CHECK(sealed IN (0,1)));
                            INSERT INTO segment(singleton,owner,slot,generation,items,bytes,started,sealed)
                                VALUES(1,$p0,$p1,0,0,0,0,1);
                            CREATE TABLE queue(payload TEXT NOT NULL CHECK(json_valid(payload)));
                            PRAGMA user_version=1;
                            """, setup, store.StoreId, i);
                    }
                    if (db.Value("PRAGMA user_version", setup) != "1")
                        throw new InvalidDataException("Unsupported buffer schema.");
                    generations.Add(Inspect(db, setup, store.StoreId, i, slots, maxItems, maxBytes, store.Owner));
                    setup.Commit();
                }
                CheckOrder(generations, slots);
                tx.Commit();
            }
        }
        catch { Dispose(); throw; }
    }

    // Named locks coordinate processes in the same desktop session. Never hold
    // the producer lock while applying a batch to the main database.
    private readonly struct Lease : IDisposable
    {
        private readonly Mutex mutex;
        internal Lease(Mutex mutex)
        {
            this.mutex = mutex;
            try
            {
                if (!mutex.WaitOne(TimeSpan.FromSeconds(10))) throw new TimeoutException("Busy ring.");
            }
            catch (AbandonedMutexException) { /* Acquired. Read committed segment state again. */ }
        }
        public void Dispose() => mutex.ReleaseMutex();
    }

    private Segment ReadSlot(int index)
    {
        using var cmd = slots[index].Db.Cmd("SELECT generation,items,bytes,started,sealed FROM segment");
        using var row = cmd.ExecuteReader();
        if (!row.Read()) throw new InvalidDataException("Missing buffer state.");
        return new(index, row.GetInt64(0), row.GetInt32(1), row.GetInt32(2), row.GetInt64(3), row.GetBoolean(4));
    }

    private IEnumerable<Segment> Snapshot() => Enumerable.Range(0, slots.Count).Select(ReadSlot);

    public bool TryEnqueue(Envelope item) => TryEnqueueBatch([item]);

    // False means that no item from this call was accepted. Never split a
    // producer batch across two independently committed database files.
    public bool TryEnqueueBatch(IReadOnlyList<Envelope> items)
    {
        if (items.Count == 0 || items.Count > maxItems) throw new ArgumentOutOfRangeException(nameof(items));
        string[] data = items.Select(store.Encode).ToArray();
        long bytes = data.Sum(s => (long)Encoding.UTF8.GetByteCount(s));
        if (bytes > maxBytes) throw new InvalidDataException("Batch is larger than an empty buffer.");
        using var write = new Lease(producer);
        // Another producer may have rotated the ring since our last call.
        // Only an unsealed segment can be reused without scanning the pool.
        var head = cachedHead is int previous ? ReadSlot(previous) : null;
        if (head == null || head.Sealed) head = Snapshot().MaxBy(s => s.Generation)!;
        long now = store.Now;
        bool rotate = head.Sealed || now - head.Started >= maxAge ||
            head.Items > maxItems - data.Length || head.Bytes > maxBytes - bytes;
        if (rotate && !head.Sealed) Seal(slots[head.Slot]);
        int index = rotate ? (int)(head.Generation % slots.Count) : head.Slot;
        if (rotate && ReadSlot(index).Items != 0) return false;
        long generation = rotate ? checked(head.Generation + 1) : head.Generation;
        var writer = slots[index];
        writer.InTransaction(_ =>
        {
            InsertPayloads(writer, data);
            if (writer.Update("""
                UPDATE segment SET generation=$generation, started=$started, items=items+$count, bytes=bytes+$bytes,
                    sealed=(items+$count >= $maxItems OR bytes+$bytes >= $maxBytes)
                """, new() {
                    ["$generation"] = generation, ["$started"] = rotate ? now : head.Started,
                    ["$count"] = data.Length, ["$bytes"] = bytes, ["$maxItems"] = maxItems, ["$maxBytes"] = maxBytes
                }) != 1) throw new InvalidDataException("Missing buffer state.");
            Fault?.Invoke("before-enqueue-commit");
        });
        cachedHead = index;
        return true;
    }

    private static void Seal(IWriteSession writer) =>
        writer.InTransaction(_ => writer.Update("UPDATE segment SET sealed=1", new()));

    // Bounded multi-row INSERTs until the gateway exposes native batches.
    // Only generated parameter names appear in SQL. The caller owns one transaction.
    private static void InsertPayloads(IWriteSession writer, string[] data)
    {
        const int limit = 128;
        for (int offset = 0; offset < data.Length; offset += limit)
        {
            int count = Math.Min(limit, data.Length - offset);
            var values = new Dictionary<string, object?>(count);
            var sql = new StringBuilder("INSERT INTO queue(payload) VALUES ");
            for (int i = 0; i < count; i++)
            {
                var name = "$p" + i;
                if (i > 0) sql.Append(',');
                sql.Append('(').Append(name).Append(')');
                values.Add(name, data[offset + i]);
            }
            if (writer.Insert(sql.ToString(), values) != count)
                throw new InvalidDataException("Incomplete buffer insertion.");
        }
    }

    public bool FlushOne(bool force = false)
    {
        using var drain = new Lease(consumer);
        Segment selected;
        var batch = new List<string>();
        using (var write = new Lease(producer))
        {
            var oldest = Snapshot().Where(s => s.Items != 0).MinBy(s => s.Generation);
            if (oldest == null) return false;
            selected = oldest;
            var slot = slots[selected.Slot];
            if (!selected.Sealed)
            {
                if (!force && store.Now - selected.Started < maxAge) return false;
                Seal(slot);
            }
            using var query = slot.Db.Cmd("SELECT payload FROM queue ORDER BY rowid");
            using var rows = query.ExecuteReader();
            while (rows.Read()) batch.Add(rows.GetString(0));
            if (batch.Count != selected.Items) throw new InvalidDataException("Incomplete buffer.");
        }
        Fault?.Invoke("before-apply");
        store.Deliver(batch);
        Fault?.Invoke("after-apply");
        using (var write = new Lease(producer))
        {
            var writer = slots[selected.Slot];
            writer.InTransaction(_ =>
            {
                if (writer.Update("""
                    UPDATE segment SET started=0,items=0,bytes=0 WHERE generation=$generation AND sealed=1 AND items=$count
                    """, new() { ["$generation"] = selected.Generation, ["$count"] = batch.Count }) != 1 ||
                    writer.Delete("DELETE FROM queue", new()) != batch.Count)
                    throw new InvalidDataException("Buffer changed while draining.");
                Fault?.Invoke("before-release");
            });
        }
        return true;
    }

    // Hosts choose the polling interval and own cancellation. Partial batches
    // survive shutdown and can also be drained explicitly with force=true.
    public async Task RunAsync(TimeSpan interval, CancellationToken token)
    {
        using var timer = new PeriodicTimer(interval);
        do
        {
            while (!token.IsCancellationRequested && FlushOne()) { }
        } while (await timer.WaitForNextTickAsync(token).ConfigureAwait(false));
    }

    public void Dispose()
    {
        foreach (var writer in slots) writer.Dispose();
        producer.Dispose();
        consumer.Dispose();
    }
    internal IEnumerable<SqliteConnection> Connections => slots.Select(slot => slot.Db);
}
