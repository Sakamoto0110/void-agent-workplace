using Microsoft.Data.Sqlite;
using System.Text.Json;

namespace Vaw.Data;

public sealed record IndexReport(long Generation, int Documents, int Passages, int Parsed, int Removed, string[] Notices)
{
    // Successful document reads include rejected handoffs. Pointers never read a file.
    public int SourceReads { get; init; }
    public int Repinned { get; init; }
    public int Blocks { get; init; }
}
public sealed record DocumentHit(string Scope, string Repository, string Identity, string Kind, string Path,
    string Revision, string State, string Authority, string Lifecycle, string Heading, string Anchor,
    int StartLine, int EndLine, string Text, string[] Links, string? Symbol, string? Package, string? Target)
{
    public DocumentHit[] AlsoAt { get; init; } = [];
}
public sealed record SearchResults(long Generation, DocumentHit[] Hits, string[] Notices);

public static partial class DocumentIndex
{
    // All documents belong to the same data owner. One call replaces its entire
    // authorized inventory. The nested version covers this disposable projection.
    private const string Schema = """
        CREATE TABLE IF NOT EXISTS doc_generation(
          singleton INTEGER PRIMARY KEY CHECK(singleton=1), version INTEGER NOT NULL,
          generation INTEGER NOT NULL, captured_at INTEGER NOT NULL) STRICT;
        INSERT OR IGNORE INTO doc_generation VALUES(1,1,0,0);
        CREATE TABLE IF NOT EXISTS doc_inventory(
          identity TEXT PRIMARY KEY, scope TEXT NOT NULL, repository TEXT NOT NULL,
          kind TEXT NOT NULL, path TEXT NOT NULL, revision TEXT NOT NULL, state TEXT NOT NULL,
          authority TEXT NOT NULL, lifecycle TEXT NOT NULL, audience TEXT NOT NULL,
          digest TEXT NOT NULL, pin TEXT NOT NULL, package TEXT, target TEXT) STRICT;
        CREATE TABLE IF NOT EXISTS doc_passage(
          id INTEGER PRIMARY KEY, identity TEXT NOT NULL REFERENCES doc_inventory(identity) ON DELETE CASCADE,
          heading TEXT NOT NULL, anchor TEXT NOT NULL, first_line INTEGER NOT NULL, last_line INTEGER NOT NULL,
          body TEXT NOT NULL, links TEXT NOT NULL, symbol TEXT) STRICT;
        CREATE INDEX IF NOT EXISTS doc_by_source ON doc_passage(identity,first_line);
        CREATE INDEX IF NOT EXISTS doc_declaration ON doc_passage(symbol) WHERE symbol IS NOT NULL;
        CREATE TABLE IF NOT EXISTS doc_block_source(
          identity TEXT PRIMARY KEY REFERENCES doc_inventory(identity) ON DELETE CASCADE,
          raw_digest TEXT NOT NULL, blocks INTEGER NOT NULL CHECK(blocks>=0)) STRICT;
        CREATE TABLE IF NOT EXISTS doc_block(
          scope TEXT NOT NULL, record_id TEXT NOT NULL,
          identity TEXT NOT NULL REFERENCES doc_block_source(identity) ON DELETE CASCADE,
          heading TEXT NOT NULL, offset INTEGER NOT NULL CHECK(offset>=0), length INTEGER NOT NULL CHECK(length>0),
          range_pin TEXT NOT NULL, PRIMARY KEY(scope,record_id)) STRICT;
        CREATE INDEX IF NOT EXISTS doc_block_by_source ON doc_block(identity,offset);
        CREATE VIRTUAL TABLE IF NOT EXISTS doc_search USING fts5(
          heading, body, symbol, tokenize='unicode61 remove_diacritics 2');
        """;

    public static IndexReport Refresh(DataStore store, IReadOnlyList<SearchScope> authorized,
        bool full = false, CancellationToken token = default) =>
        RefreshCore(store, authorized, full, token, false);

    public static IndexReport EnrollWorkspace(DataStore store, IReadOnlyList<SearchScope> authorized,
        CancellationToken token = default) => authorized.Count >= 2 ? RefreshCore(store, authorized, false, token, true)
            : throw new InvalidOperationException("Expected a workspace and its members.");

    public static IndexReport EnrollProject(DataStore store, IReadOnlyList<SearchScope> authorized,
        CancellationToken token = default) => authorized.Count == 1 && authorized[0].CommittedSources != null
            ? RefreshCore(store, authorized, false, token, true)
            : throw new InvalidOperationException("Expected a reviewed standalone commit.");

    private static IndexReport RefreshCore(DataStore store, IReadOnlyList<SearchScope> authorized,
        bool full, CancellationToken token, bool enroll)
    {
        List<string> notices = [];
        IndexReport? result = null;
        store.UpdateIndex((writer, tx) =>
        {
            var db = writer.Db;
            if (enroll) store.EnrollDocuments(tx, authorized);
            var selected = DocumentAccess.Check(db, tx, authorized, store);
            db.Exec(Schema, tx);
            var old = InventoryRows(db, tx).ToArray();
            // Normalized Markdown can survive a BOM or line ending change while
            // every byte range moves. Old projections lack these pins entirely.
            var raw = BlockPins(db, tx);
            var pending = Material.Collect(selected, notices, token, out int sourceReads, retainMarkdown: true);
            if (enroll && (notices.Count != 0 || pending.Count != selected.Sum(s => s.Sources.Length)))
                throw new InvalidDataException("Cannot enroll an incomplete document pack.");
            int documents = pending.Count, removed = 0, repinned = 0;
            foreach (var (id, pin, previous) in old)
            {
                token.ThrowIfCancellationRequested();
                // Recompute the entire old pin from freshly authorized inputs.
                // Reuse passages only when every field except the revision matches.
                if (!full && pending.TryGetValue(id, out var current) && current.PinAt(previous) == pin &&
                    current.RawDigest == raw.GetValueOrDefault(id))
                {
                    if (current.Scope.Revision != previous)
                    {
                        writer.Update("UPDATE doc_inventory SET revision=$revision,pin=$pin WHERE identity=$id",
                            new() { ["$revision"] = current.Scope.Revision, ["$pin"] = current.Pin, ["$id"] = id });
                        repinned++;
                    }
                    pending.Remove(id);
                    continue;
                }
                writer.Delete("DELETE FROM doc_search WHERE rowid IN (SELECT id FROM doc_passage WHERE identity=$id)",
                    new() { ["$id"] = id });
                writer.Delete("DELETE FROM doc_inventory WHERE identity=$id", new() { ["$id"] = id });
                removed++;
            }
            foreach (var item in pending.Values)
            {
                token.ThrowIfCancellationRequested();
                Insert(writer, item, token);
            }
            if (full || pending.Count + removed + repinned != 0 || db.Value("SELECT generation FROM doc_generation", tx) == "0")
                writer.Update("UPDATE doc_generation SET generation=generation+1,captured_at=$now WHERE singleton=1",
                    new() { ["$now"] = store.Now });
            int count = int.Parse(db.Value("SELECT count(*) FROM doc_passage", tx)!);
            if (db.Value("SELECT count(*) FROM doc_search", tx) != count.ToString())
                throw new InvalidDataException("Full-text projection is incomplete.");
            token.ThrowIfCancellationRequested();
            result = new(Generation(db, tx), documents, count, pending.Count, removed, [.. notices])
            {
                SourceReads = sourceReads, Repinned = repinned,
                Blocks = int.Parse(db.Value("SELECT count(*) FROM doc_block", tx)!)
            };
        });
        return result!;
    }

    private static long Generation(SqliteConnection db, SqliteTransaction tx) =>
        long.Parse(db.Value("SELECT generation FROM doc_generation WHERE singleton=1 AND version=1", tx)
            ?? throw new InvalidDataException("Unknown documentation projection."));

    private static Dictionary<string, string> Inventory(SqliteConnection db, SqliteTransaction tx) =>
        InventoryRows(db, tx).ToDictionary(row => row.Id, row => row.Pin, StringComparer.Ordinal);

    private static IEnumerable<(string Id, string Pin, string Revision)> InventoryRows(SqliteConnection db, SqliteTransaction tx)
    {
        _ = Generation(db, tx);
        using var cmd = db.Cmd("SELECT identity,pin,revision FROM doc_inventory", tx);
        using var r = cmd.ExecuteReader();
        while (r.Read()) yield return (r.GetString(0), r.GetString(1), r.GetString(2));
    }

    private static void Insert(IWriteSession writer, Material item, CancellationToken token)
    {
        var s = item.Source;
        writer.Insert("""
            INSERT INTO doc_inventory(identity,scope,repository,kind,path,revision,state,authority,lifecycle,
              audience,digest,pin,package,target)
            VALUES($id,$scope,$repo,$kind,$path,$revision,$state,$authority,$life,$audience,$digest,$pin,$package,$target)
            """, new() {
                ["$id"] = item.Key, ["$scope"] = item.Scope.Id, ["$repo"] = item.Scope.Repository, ["$kind"] = s.Kind,
                ["$path"] = s.Path, ["$revision"] = item.Scope.Revision, ["$state"] = item.Scope.State,
                ["$authority"] = s.Role, ["$life"] = s.Lifecycle, ["$audience"] = s.Audience,
                ["$digest"] = item.Digest, ["$pin"] = item.Pin, ["$package"] = s.Package, ["$target"] = s.Target
            });
        if (item.RawDigest != null) InsertBlocks(writer, item, token);
        IEnumerable<DocumentPassage> passages = s.Kind == "pointer"
            ? [new(s.Heading!, s.Line == null ? s.Heading! : "L" + s.Line, s.Line ?? 0, s.Line ?? 0, "", [])]
            : Passages.Extract(s.Kind, item.Text);
        int matches = 0;
        foreach (var p in passages)
        {
            token.ThrowIfCancellationRequested();
            string? symbol = s.Symbol != null && s.Heading == p.Heading ? s.Symbol : null;
            if (symbol != null) matches++;
            writer.Insert("""
                INSERT INTO doc_passage(identity,heading,anchor,first_line,last_line,body,links,symbol)
                VALUES($id,$heading,$anchor,$start,$end,$body,$links,$symbol)
                """, new() {
                    ["$id"] = item.Key, ["$heading"] = p.Heading, ["$anchor"] = p.Anchor,
                    ["$start"] = p.StartLine, ["$end"] = p.EndLine, ["$body"] = p.Text,
                    ["$links"] = JsonSerializer.Serialize(p.Links), ["$symbol"] = symbol
                });
            writer.Insert("""
                INSERT INTO doc_search(rowid,heading,body,symbol)
                VALUES(last_insert_rowid(),$heading,$body,$symbol)
                """, new() { ["$heading"] = p.Heading, ["$body"] = p.Text, ["$symbol"] = symbol });
        }
        if (s.Symbol != null && matches != 1)
            throw new InvalidDataException($"Expected one declaration of {s.Symbol} in {s.Path}.");
    }
}
