using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public sealed record DocumentQuery(string Text, string? Package = null, string? Target = null,
    string? Revision = null, bool Historical = false, int Limit = 12, bool Expand = true);

public static partial class DocumentIndex
{
    private static readonly HashSet<string> Stop = new(
        ("how what does the why who where from are which when for with and that can was did " +
         "this those these will would should could have has need needs again other without " +
         "qual quais onde como quando que dos das para uma por são com sem meu minha pra pros " +
         "vou ter ele está faço preciso nesta outros outras posso deve").Split(' '), StringComparer.OrdinalIgnoreCase);

    // Count each concept once, even if its local spelling and translation both
    // appear. A section inherits some context from its own document title.
    private static double Relevance(DocumentHit hit, double bm25, string title,
        Dictionary<string, string> concepts)
    {
        int Coverage(string value)
        {
            var lookup = concepts.GetAlternateLookup<ReadOnlySpan<char>>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var word in Regex.EnumerateMatches(value, @"[\p{L}\p{Nd}]+"))
                if (lookup.TryGetValue(value.AsSpan(word.Index, word.Length), out var concept))
                    seen.Add(concept);
            return seen.Count;
        }

        double authority = hit.Authority switch
        {
            "Contract" or "Public policy" => 1.25,
            "Planning or evidence" or "Task context" => 0.85,
            "Validation" when !concepts.ContainsKey("schema") => 0.6,
            _ => 1
        };
        return -bm25 * authority * (1 + Coverage(hit.Text) + 0.5 * Coverage(title));
    }

    public static SearchResults Find(DataStore store, IReadOnlyList<SearchScope> authorized,
        DocumentQuery query, CancellationToken token = default)
    {
        lock (store.Gate)
        {
            using var tx = store.Db.BeginTransaction(deferred: true);
            var result = Find(store.Db, tx, authorized, query, token, store);
            tx.Commit();
            return result;
        }
    }

    internal static SearchResults Find(SqliteConnection db, SqliteTransaction tx, IReadOnlyList<SearchScope> authorized,
        DocumentQuery query, CancellationToken token, DataStore? store = null)
    {
        string text = query.Text.Trim();
        if (query.Limit is < 1 or > 100 || text.Length > 512)
            throw new ArgumentException("Use a query up to 512 characters and a limit from 1 to 100.");
        authorized = DocumentAccess.Check(db, tx, authorized, store);
        var notices = new List<string>();
        var old = Inventory(db, tx);
        var valid = new List<string>();
        foreach (var (key, current) in Material.Collect(authorized, notices, token))
        {
            var s = current.Source;
            if (current.Pin != old.GetValueOrDefault(key)) { notices.Add($"Refresh required: {key}"); continue; }
            if ((!query.Historical && s.Lifecycle != "current") ||
                query.Package != null && s.Package != query.Package || query.Target != null && s.Target != query.Target ||
                query.Revision != null && current.Scope.Revision != query.Revision) continue;
            valid.Add(key);
        }
        string ids = JsonSerializer.Serialize(valid);
        long version = Generation(db, tx);
        // Exact matches keep the full spelling. FTS tokenization must not turn
        // contract versions, operator punctuation or overloads into synonyms.
        var exact = new List<string>();
        using (var cmd = db.Cmd("""
            SELECT DISTINCT symbol FROM doc_passage WHERE symbol IS NOT NULL
              AND identity IN (SELECT value FROM json_each($p0)) ORDER BY length(symbol) DESC, symbol
            """, tx, ids))
        using (var reader = cmd.ExecuteReader())
        {
            while (reader.Read())
            {
                string symbol = reader.GetString(0);
                if (text.Equals(symbol, StringComparison.Ordinal) ||
                    Regex.IsMatch(text, @"(?<![\w.:/-])" + Regex.Escape(symbol) + @"(?![\w:/(-]|\.\w)"))
                    exact.Add(symbol);
            }
        }

        bool browse = text.Length == 0;
        bool technical = Regex.IsMatch(text,
            @"(?<![\w.:/-])(?:[\w.:-]+(?:/\d+(?:\.\d+)*|\([^()]*\)|::[\w.-]+)|\w+_\w+)(?![\w:/(-]|\.\w)");
        string phrase = Regex.Match(text, "[\"“]([^\"”]+)[\"”]").Groups[1].Value;
        string[] terms = Regex.Matches(text, @"[\p{L}\p{Nd}_]+")
            .Select(m => m.Value).Where(w => w.Length > 2 && !Stop.Contains(w))
            .Distinct(StringComparer.OrdinalIgnoreCase).Take(20).ToArray();
        bool lexical = !browse && exact.Count == 0 && !technical;
        if (lexical && terms.Length == 0) return new(version, [], [.. notices]);
        // Expand ordinary words within one explicitly selected vocabulary only.
        // Preserve the original, exact symbol and quoted phrase in all modes.
        var concepts = terms.ToDictionary(w => w, StringComparer.OrdinalIgnoreCase);
        if (query.Expand && lexical && authorized.Count == 1)
        {
            var glossary = authorized[0].Glossary;
            foreach (var term in terms)
                if (glossary.TryGetValue(term, out string? translation))
                    concepts[term] = concepts[translation] = translation;
        }
        string expression = string.Join(" OR ", concepts.Keys.Select(w => $"\"{w}\""));
        string join = lexical ? "JOIN doc_search ON doc_search.rowid=p.id" : "";
        const string firstPassage = "p.id=(SELECT min(id) FROM doc_passage WHERE identity=p.identity)";
        string condition = browse ? firstPassage : lexical ? "doc_search MATCH $query"
            : exact.Count > 0 ? "p.symbol IN (SELECT value FROM json_each($query))"
            : "i.identity=$query AND " + firstPassage;
        string rank = lexical ? "bm25(doc_search,3,1,12)" : "p.first_line";
        string title = lexical ? """
            (SELECT heading FROM doc_passage WHERE identity=p.identity ORDER BY first_line,id LIMIT 1)
            """ : "''";
        using var select = db.Cmd($"""
            SELECT i.scope,i.repository,i.identity,i.kind,i.path,i.revision,i.state,i.authority,i.lifecycle,
                   p.heading,p.anchor,p.first_line,p.last_line,p.body,p.links,p.symbol,i.package,i.target,
                   CASE WHEN $phrase='' THEN 0 WHEN instr(lower(p.heading),lower($phrase))>0 THEN 0
                        WHEN instr(lower(p.body),lower($phrase))>0 THEN 1 ELSE 2 END AS literal,
                   {rank} AS score,{title}
            FROM doc_inventory i JOIN doc_passage p ON p.identity=i.identity {join}
            WHERE i.identity IN (SELECT value FROM json_each($p0)) AND ({condition})
            ORDER BY CASE WHEN i.lifecycle='current' THEN 0 ELSE 1 END,
              literal,score,i.identity,p.anchor,p.first_line
            """, tx, ids);
        select.Parameters.AddWithValue("$phrase", phrase);
        if (!browse) select.Parameters.AddWithValue("$query",
            lexical ? expression : exact.Count > 0 ? JsonSerializer.Serialize(exact) : text);
        var hits = new List<DocumentHit>();
        var matches = new List<(DocumentHit Hit, int Literal, double Score)>();
        var declarations = new HashSet<string>(StringComparer.Ordinal);
        bool ambiguous = false;
        var groups = new Dictionary<(string Heading, string Body), int>();
        using (var r = select.ExecuteReader())
        {
            while (r.Read())
            {
                token.ThrowIfCancellationRequested();
                if (!authorized.Any(scope => scope.Id == r.GetString(0) && scope.Repository == r.GetString(1) &&
                    r.GetString(2).StartsWith(scope.Id + "::", StringComparison.Ordinal)))
                    throw new InvalidDataException("The indexed document no longer belongs to its selected repository.");
                string? Nullable(int i) => r.IsDBNull(i) ? null : r.GetString(i);
                var hit = new DocumentHit(r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3),
                    r.GetString(4), r.GetString(5), r.GetString(6), r.GetString(7), r.GetString(8),
                    r.GetString(9), r.GetString(10), r.GetInt32(11), r.GetInt32(12), r.GetString(13),
                    JsonSerializer.Deserialize<string[]>(r.GetString(14))!, Nullable(15), Nullable(16), Nullable(17));
                if (exact.Count > 0 && hit.Symbol is string symbol && !declarations.Add(symbol)) ambiguous = true;
                if (lexical)
                    matches.Add((hit, r.GetInt32(18), Relevance(hit, r.GetDouble(19), r.GetString(20), concepts)));
                else if (hits.Count < query.Limit) hits.Add(hit);
            }
        }
        foreach (var (hit, _, _) in matches.OrderBy(m => m.Hit.Lifecycle != "current")
                     .ThenBy(m => m.Literal).ThenByDescending(m => m.Score))
        {
            token.ThrowIfCancellationRequested();
            var key = (hit.Heading, hit.Text);
            if (groups.TryGetValue(key, out int index))
            {
                var first = hits[index];
                hits[index] = first with { AlsoAt = [.. first.AlsoAt, hit] };
                continue;
            }
            if (hits.Count >= query.Limit) continue;
            if (hit.Text.Length > 0) groups.Add(key, hits.Count);
            hits.Add(hit);
        }
        if (ambiguous) notices.Add("Multiple declarations. Select a package and target.");
        return new(version, [.. hits], [.. notices]);
    }
}
