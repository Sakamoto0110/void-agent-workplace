namespace Vaw.Data;

public sealed record TraceEntry(string Owner, string Id, string Kind, long SentAt, string Outcome,
    string? Source, string? Revision, string? Level, string? Sample, string? MeasurementSource,
    string? Severity, string? Component);

public static class OperationTrace
{
    // Reads one snapshot per owner. Never infer a common revision across attempts.
    public static TraceEntry[] Read(DataStore global, DataStore local, string installation, string operation)
    {
        DataStore.CheckId(installation);
        DataStore.CheckId(operation);
        var entries = new List<TraceEntry>();
        Collect(global, null);
        Collect(local, installation);
        return entries.OrderBy(row => row.SentAt).ThenBy(row => row.Owner, StringComparer.Ordinal)
            .ThenBy(row => row.Id, StringComparer.Ordinal).ToArray();

        void Collect(DataStore store, string? expected)
        {
            lock (store.Gate)
            {
                using var tx = store.Db.BeginTransaction(deferred: true);
                if (store.Db.Value("SELECT id FROM store_meta WHERE owner IS $p0", tx, expected) != store.StoreId)
                    throw new InvalidDataException("Trace store does not match the requested installation.");
                using var cmd = store.Db.Cmd("""
                    SELECT e.id,e.kind,e.sent_at,e.outcome,coalesce(o.source,a.source),
                           coalesce(o.revision,t.revision,a.revision,v.revision,c.revision,p.revision),
                           t.level,t.sample,t.source,l.severity,l.component
                    FROM events e
                    LEFT JOIN operation_sources o ON e.id=o.event_id AND e.installation=o.installation
                    LEFT JOIN validation_attempts a ON e.id=a.event_id AND e.installation=a.installation
                    LEFT JOIN validation_timeline v ON e.id=v.event_id AND e.installation=v.installation
                    LEFT JOIN catalog_observations c ON e.id=c.event_id AND e.installation=c.installation
                    LEFT JOIN projects p ON e.id=p.event_id AND e.installation=p.installation
                    LEFT JOIN telemetry t ON e.id=t.event_id AND e.installation=t.installation AND e.operation=t.operation
                    LEFT JOIN logs l ON e.id=l.event_id
                    WHERE e.operation=$p0 AND e.installation=$p1
                    """, tx, operation, installation);
                using (var r = cmd.ExecuteReader())
                {
                    string? Text(int i) => r.IsDBNull(i) ? null : r.GetString(i);
                    while (r.Read()) entries.Add(new(expected == null ? "global" : "local",
                        r.GetString(0), r.GetString(1), r.GetInt64(2), r.GetString(3), Text(4), Text(5),
                        Text(6), Text(7), Text(8), Text(9), Text(10)));
                }
                tx.Commit();
            }
        }
    }
}
