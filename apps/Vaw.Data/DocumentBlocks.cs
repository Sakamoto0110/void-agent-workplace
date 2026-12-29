using Microsoft.Data.Sqlite;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Vaw.Data;

public sealed record BlockPointer(string Scope, string Repository, string Identity, string Path, string Revision,
    string State, string Id, string Heading, int Offset, int Length, string Sha256);
public sealed record BlockListing(long Generation, BlockPointer[] Blocks, string[] Notices);
public sealed record BlockResult(long Generation, BlockPointer? Pointer, string? Text, string[] Notices);

public static partial class DocumentIndex
{
    private static Dictionary<string, string> BlockPins(SqliteConnection db, SqliteTransaction tx)
    {
        var pins = new Dictionary<string, string>(StringComparer.Ordinal);
        using var cmd = db.Cmd("""
            SELECT identity,raw_digest FROM doc_block_source s
            WHERE blocks=(SELECT count(*) FROM doc_block b WHERE b.identity=s.identity)
            """, tx);
        using var rows = cmd.ExecuteReader();
        while (rows.Read()) pins.Add(rows.GetString(0), rows.GetString(1));
        return pins;
    }

    // Identical text can also appear inside a fenced example. Bind its physical
    // position as well as its content so a shifted pointer cannot select it.
    private static string RangePin(string key, int offset, string digest) =>
        SearchScope.Hash(FormattableString.Invariant($"{key}:{offset}:{digest}"));

    private static void InsertBlocks(IWriteSession writer, Material item, CancellationToken token)
    {
        List<MarkdownBlock> blocks = item.Markdown == null ? [] : MarkdownBlocks.Parse(item.Markdown, item.Key, token);
        writer.Insert("INSERT INTO doc_block_source(identity,raw_digest,blocks) VALUES($identity,$raw,$count)",
            new() { ["$identity"] = item.Key, ["$raw"] = item.RawDigest, ["$count"] = blocks.Count });
        foreach (var block in blocks)
        {
            token.ThrowIfCancellationRequested();
            int changed = writer.Insert("""
                INSERT INTO doc_block(scope,record_id,identity,heading,offset,length,range_pin)
                VALUES($scope,$id,$identity,$heading,$offset,$length,$digest)
                ON CONFLICT(scope,record_id) DO NOTHING
                """, new() {
                    ["$scope"] = item.Scope.Id, ["$id"] = block.Id, ["$identity"] = item.Key,
                    ["$heading"] = block.Heading, ["$offset"] = block.Offset, ["$length"] = block.Length,
                    ["$digest"] = RangePin(item.Key, block.Offset, block.Sha256)
                });
            if (changed != 1)
                throw new InvalidDataException($"Duplicate document block in {item.Scope.Id}: {block.Id}");
        }
    }

    // A lookup accepts a scoped ID, never a caller-supplied path or byte range.
    public static BlockResult ReadBlock(DataStore store, IReadOnlyList<SearchScope> authorized, string scope,
        string id, CancellationToken token = default)
    {
        DataStore.CheckId(scope);
        if (!MarkdownBlocks.ValidId(id)) throw new ArgumentException("Invalid document block identifier.");
        var result = ReadBlocks(store, authorized, [scope], scope, id, token, out string? text);
        return new(result.Generation, result.Blocks.SingleOrDefault(), text, result.Notices);
    }

    // Expected members describe coverage only. They never extend the authorization
    // supplied by the caller, even if the local index still contains their rows.
    public static BlockListing ListBlocks(DataStore store, IReadOnlyList<SearchScope> authorized,
        IReadOnlyList<string>? expectedScopes = null, CancellationToken token = default) =>
        ReadBlocks(store, authorized, expectedScopes, null, null, token, out _);

    private static BlockListing ReadBlocks(DataStore store, IReadOnlyList<SearchScope> authorized,
        IReadOnlyList<string>? expectedScopes, string? scopeId, string? id, CancellationToken token, out string? text)
    {
        text = null;
        List<string> notices = [];
        List<BlockPointer> blocks = [];
        lock (store.Gate)
        {
            token.ThrowIfCancellationRequested();
            var db = store.Db;
            using var tx = db.BeginTransaction(deferred: true);
            var selected = DocumentAccess.Check(db, tx, authorized, store);
            var ids = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var scope in selected)
            {
                scope.Validate();
                if (!ids.Add(scope.Id)) throw new InvalidDataException("Duplicate scope.");
            }
            foreach (string expected in (expectedScopes ?? []).Distinct(StringComparer.Ordinal))
            {
                DataStore.CheckId(expected);
                if (!selected.Any(s => s.Id == expected))
                    notices.Add($"Scope omitted or access revoked: {expected}");
            }
            if (db.Value("SELECT count(*) FROM sqlite_schema WHERE name IN ('doc_block','doc_block_source')", tx) != "2")
                return new(0, [], [.. notices, "Refresh required: block projection unavailable."]);
            long generation = Generation(db, tx);
            // When callers do not supply a roster, still signal partial coverage
            // without returning any names from undisclosed scopes.
            if (expectedScopes == null)
            {
                string catalog = db.Value("PRAGMA user_version", tx) == "3" ? store.DocumentRoster(tx) : "doc_inventory";
                if (db.Value($"SELECT 1 FROM {catalog} WHERE scope NOT IN (SELECT value FROM json_each($p0)) LIMIT 1",
                    tx, JsonSerializer.Serialize(ids)) != null)
                    notices.Add("Some document scopes were omitted or revoked.");
            }
            foreach (var scope in selected)
            {
                if (scopeId != null && scope.Id != scopeId) continue;
                token.ThrowIfCancellationRequested();
                if (!Directory.Exists(scope.Root))
                {
                    notices.Add(scope.Optional ? $"Optional scope unavailable: {scope.Id}" : $"Scope unavailable: {scope.Id}");
                    continue;
                }

                // Resolve exactly one source by primary key for point reads. Never
                // open any other source to compensate for a missing or revoked ID.
                string? target = id == null ? null : db.Value(
                    "SELECT identity FROM doc_block WHERE scope=$p0 AND record_id=$p1", tx, scope.Id, id);
                var sources = scope.Sources.Where(MarkdownBlocks.Eligible)
                    .Where(s => id == null || scope.Id + "::" + s.Id == target).ToArray();
                if (sources.Length == 0)
                {
                    notices.Add(id == null ? $"No approved current documents: {scope.Id}" : $"Block unavailable: {scope.Id}::{id}");
                    continue;
                }
                int indexed = 0;
                foreach (var source in sources)
                {
                    token.ThrowIfCancellationRequested();
                    string key = scope.Id + "::" + source.Id;
                    try
                    {
                        var rows = ReadSource(db, tx, scope, source, key, id, token, out string? body);
                        if (rows == null) notices.Add($"Refresh required: {key}");
                        else
                        {
                            indexed++;
                            blocks.AddRange(rows);
                            if (id != null) text = body;
                        }
                    }
                    catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException)
                    { notices.Add($"Missing source: {key}"); }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException or DecoderFallbackException)
                    { notices.Add($"Source unavailable or stale: {key}"); }
                }
                if (id == null && indexed == sources.Length && db.Value("""
                    SELECT 1 FROM doc_block_source b JOIN doc_inventory i USING(identity)
                    WHERE i.scope=$p0 LIMIT 1 OFFSET $p1
                    """, tx, scope.Id, indexed) != null)
                    notices.Add($"Some indexed documents were omitted or revoked: {scope.Id}");
            }
            token.ThrowIfCancellationRequested();
            tx.Commit();
            return new(generation, [.. blocks], [.. notices]);
        }
    }

    private static List<BlockPointer>? ReadSource(SqliteConnection db, SqliteTransaction tx, SearchScope scope,
        SearchSource source, string key, string? id, CancellationToken token, out string? text)
    {
        text = null;
        string folder = RecoveryFiles.Folder(scope.Root);
        string raw;
        int count;
        using (var cmd = db.Cmd("""
            SELECT i.digest,i.pin,s.raw_digest,s.blocks FROM doc_inventory i JOIN doc_block_source s USING(identity)
            WHERE i.identity=$p0 AND i.scope=$p1 AND i.repository=$p2 AND i.path=$p3 AND i.revision=$p4 AND i.state=$p5
            """, tx, key, scope.Id, scope.Repository, source.Path, scope.Revision, scope.State))
        using (var row = cmd.ExecuteReader())
        {
            if (!row.Read() || Material.PinFor(scope, source, folder, scope.Revision, row.GetString(0)) != row.GetString(1))
                return null;
            raw = row.GetString(2);
            count = row.GetInt32(3);
        }
        if (scope.ReviewedHashes != null && (!scope.ReviewedHashes.TryGetValue(source.Path, out string? approved) ||
            !string.Equals(approved, raw, StringComparison.OrdinalIgnoreCase))) return null;

        // Keep a single read-shared handle from the raw file check through the
        // last seek. The enclosing file can change without moving the record.
        using var stream = SearchScope.OpenSource(folder, source.Path);
        if (Convert.ToHexString(SHA256.HashData(stream)) != raw) return null;
        List<BlockPointer> result = [];
        const string query = "SELECT record_id,heading,offset,length,range_pin FROM doc_block WHERE scope=$p0 AND identity=$p1";
        using var select = id == null ? db.Cmd(query + " ORDER BY offset", tx, scope.Id, key)
            : db.Cmd(query + " AND record_id=$p2", tx, scope.Id, key, id);
        using var rows = select.ExecuteReader();
        while (rows.Read())
        {
            token.ThrowIfCancellationRequested();
            long offset = rows.GetInt64(2), length = rows.GetInt64(3);
            if (offset < 0 || length <= 0 || length > stream.Length - offset) return null;
            stream.Position = offset;
            byte[] range = new byte[length];
            stream.ReadExactly(range);
            if (MarkdownBlocks.Parse(range, key, token) is not [var block] ||
                block.Id != rows.GetString(0) || block.Heading != rows.GetString(1) || block.Offset != 0 ||
                block.Length != length || RangePin(key, (int)offset, block.Sha256) != rows.GetString(4)) return null;
            result.Add(new(scope.Id, scope.Repository, key, source.Path, scope.Revision, scope.State,
                block.Id, block.Heading, (int)offset, block.Length, block.Sha256));
            if (id != null) text = Encoding.UTF8.GetString(range);
        }
        return result.Count == (id == null ? count : 1) ? result : null;
    }
}
