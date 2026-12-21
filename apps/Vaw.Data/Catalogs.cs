using System.Text.Json;

namespace Vaw.Data;

public sealed record CatalogReport(int Installations, int Capabilities, int Skills, int Packages,
    int Written, int Changed, int Missing, int MissingIndexes = 0);

public static class Catalogs
{
    internal sealed record Key(string Installation, string Type, string Name, string Version, string Source);
    private sealed record Previous(string Revision, string? Hash);

    // One global store tracks one selected runtime. A missing source supersedes only
    // observations from this importer, never hand-authored events or validation evidence.
    public static CatalogReport Rebuild(DataStore store, string runtime, string revision)
    {
        if (revision.Length is not (40 or 64) || !revision.All(char.IsAsciiHexDigitLower))
            throw new InvalidDataException("Expected a lowercase source revision.");
        lock (store.Gate)
        {
            if (store.Db.Value("SELECT 1 FROM store_meta WHERE owner IS NOT NULL") != null)
                throw new InvalidDataException("Runtime catalogs require a global data store.");

            var prior = new Dictionary<Key, Previous>();
            long observed = store.Now;
            using (var cmd = store.Db.Cmd("""
                SELECT installation, type, name, version, source, revision, hash, observed_at
                FROM catalog_current WHERE event_id GLOB 'catalog-source-*'
                """))
            using (var rows = cmd.ExecuteReader())
            {
                while (rows.Read())
                {
                    var key = new Key(rows.GetString(0), rows.GetString(1), rows.GetString(2),
                        rows.GetString(3), rows.GetString(4));
                    prior.Add(key, new(rows.GetString(5), rows.IsDBNull(6) ? null : rows.GetString(6)));
                    // The current view orders observations by timestamp even when the clock stalls.
                    observed = Math.Max(observed, checked(rows.GetInt64(7) + 1));
                }
            }

            var sources = new CatalogSources();
            var current = sources.Read(runtime);
            // A standalone receipt has no platform version. When its manifest goes
            // missing, retain the last observed version rather than inventing one.
            foreach (var key in prior.Keys.Where(x => x.Type == "package" && x.Version != "unknown"))
                current.Remove(key with { Version = "unknown" });
            foreach (var key in prior.Keys) current.TryAdd(key, null);
            var operation = $"catalog-rebuild-{Guid.NewGuid():N}";
            var events = new List<Envelope>();
            int changed = 0;
            foreach (var (key, hash) in current)
            {
                if (prior.TryGetValue(key, out var previous))
                {
                    if (previous.Hash == hash && (hash == null || previous.Revision == revision)) continue;
                    if (previous.Hash != null && hash != null) changed++;
                }
                var body = JsonSerializer.SerializeToElement(new {
                    type = key.Type, name = key.Name, version = key.Version, source = key.Source,
                    revision, hash, status = hash == null ? "missing" : "present"
                });
                events.Add(new($"catalog-source-{Guid.NewGuid():N}", key.Installation, operation,
                    "catalog", observed, body));
            }
            store.Write(events);
            int Count(string type) => current.Count(x => x.Key.Type == type && x.Value != null);
            return new(Count("installation"), Count("capability"), Count("skill"), Count("package"),
                events.Count, changed, current.Count(x => x.Value == null), sources.MissingIndexes);
        }
    }
}
