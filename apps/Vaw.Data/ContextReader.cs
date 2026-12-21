using System.Text;
using System.Text.RegularExpressions;

namespace Vaw.Data;

// Supplied by a reviewed task definition. Search nominates a section but cannot
// turn a mention into a fact. Each selector has to resolve in one paragraph.
public sealed record EvidenceSelector(string Field, string Anchor, string SectionSha256, string Literal);
public sealed record ContextRead(string Status, string Payload, int RemainingBytes)
{
    public bool Available => Status == "available";
}

// One selection in one document. The caller owns the authorization resolver.
// Keep coordinates and digests only. Never retain a cached body or a permission.
public sealed class ContextReader
{
    private readonly DataStore store;
    private readonly Func<IReadOnlyList<SearchScope>> authorized;
    private readonly string scopeId, identity, revision, state, path, repository, anchor, selectedDigest;
    private readonly EvidenceSelector[] fields;
    private int remaining;

    public ContextReader(DataStore store, Func<IReadOnlyList<SearchScope>> authorized, DocumentHit selection,
        IEnumerable<EvidenceSelector> fields, int byteBudget)
    {
        if (byteBudget < 1) throw new ArgumentOutOfRangeException(nameof(byteBudget));
        this.store = store;
        this.authorized = authorized;
        this.fields = fields.ToArray();
        if (this.fields.Length is < 1 or > 64 || this.fields.Any(f =>
            !Regex.IsMatch(f.Field, @"\A[a-z][a-z0-9-]{0,47}\z") || string.IsNullOrWhiteSpace(f.Literal) ||
            f.SectionSha256.Length != 64 || !f.SectionSha256.All(char.IsAsciiHexDigit)))
            throw new ArgumentException("Expected reviewed field names, section digests and literal evidence.");
        scopeId = selection.Scope;
        identity = selection.Identity;
        revision = selection.Revision;
        state = selection.State;
        repository = selection.Repository;
        path = selection.Path;
        anchor = selection.Anchor;
        selectedDigest = SearchScope.Hash(selection.Text);
        remaining = byteBudget;
    }

    public ContextRead Read(IReadOnlyList<string> requested, CancellationToken token = default)
    {
        string[] names = requested.Distinct(StringComparer.Ordinal).ToArray();
        if (names.Length == 0 || names.Any(n => !fields.Any(f => f.Field == n)))
            throw new ArgumentException("Select one or more declared fields.");

        lock (store.Gate)
        {
            token.ThrowIfCancellationRequested();
            ContextRead Reject(string reason) => new(reason, "", remaining);
            Material source;
            try
            {
                var grants = authorized();
                using var tx = store.Db.BeginTransaction(deferred: true);
                var matches = DocumentAccess.Check(store.Db, tx, grants, store).Where(s => s.Id == scopeId).ToArray();
                if (matches.Length != 1) return Reject("unavailable");
                var scope = matches[0];
                scope.Validate();
                var entry = scope.Sources.SingleOrDefault(s => scope.Id + "::" + s.Id == identity);
                if (entry == null || entry.Lifecycle != "current" ||
                    entry.Kind is not ("contract" or "doc" or "adr" or "policy")) return Reject("unavailable");
                if (scope.Revision != revision || scope.State != state || scope.Repository != repository ||
                    entry.Path != path) return Reject("stale");

                // Revalidate only the selected source. Do not follow any links or
                // perform a new fuzzy search to fill a missing field.
                var narrowed = scope with { Sources = [entry] };
                if (!Material.Collect([narrowed], [], token).TryGetValue(identity, out var current))
                    return Reject("unavailable");
                source = current;
                var pin = store.Db.Value("""
                    SELECT pin FROM doc_inventory WHERE identity=$p0 AND scope=$p1 AND repository=$p2
                    """, tx, identity, scopeId, repository);
                if (pin != source.Pin) return Reject("stale");
                tx.Commit();
            }
            catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException
                                      or System.Text.Json.JsonException or DecoderFallbackException
                                      or Microsoft.Data.Sqlite.SqliteException)
            {
                return Reject("unavailable");
            }
            var sections = Passages.Extract(source.Source.Kind, source.Text).ToDictionary(s => s.Anchor);
            if (!sections.TryGetValue(anchor, out var selected) || SearchScope.Hash(selected.Text) != selectedDigest)
                return Reject("stale");

            var result = new StringBuilder($"{identity} {repository}@{revision} {state} {path}\n");
            foreach (string name in names)
            {
                token.ThrowIfCancellationRequested();
                string? value = null;
                List<string> locations = [];
                foreach (var field in fields.Where(f => f.Field == name))
                {
                    if (!sections.TryGetValue(field.Anchor, out var section)) return Reject("missing");
                    if (!SearchScope.Hash(section.Text).Equals(field.SectionSha256, StringComparison.OrdinalIgnoreCase))
                        return Reject("stale");
                    var matches = Paragraphs(section).Where(p => p.Text.Contains(field.Literal, StringComparison.Ordinal))
                        .Take(2).ToArray();
                    if (matches.Length == 0) return Reject("missing");
                    if (matches.Length > 1) return Reject("ambiguous");
                    var part = matches[0];
                    if (value != null && value != part.Text) return Reject("conflict");
                    value = part.Text;
                    locations.Add($"#{field.Anchor} L{part.Start}-{part.End}");
                }
                result.Append(name).Append(' ').AppendJoin(", ", locations).Append('\n').Append(value).Append('\n');
            }
            string payload = result.ToString();
            int size = Encoding.UTF8.GetByteCount(payload);
            if (size > remaining) return Reject("budget");
            token.ThrowIfCancellationRequested();
            remaining -= size;
            return new("available", payload, remaining);
        }
    }

    private static IEnumerable<(string Text, int Start, int End)> Paragraphs(DocumentPassage section)
    {
        string[] lines = section.Text.Split('\n');
        for (int start = 0; start < lines.Length;)
        {
            if (string.IsNullOrWhiteSpace(lines[start])) { start++; continue; }
            int end = start + 1;
            while (end < lines.Length && !string.IsNullOrWhiteSpace(lines[end])) end++;
            yield return (string.Join(' ', lines[start..end].Select(l => l.Trim())),
                section.StartLine + start, section.StartLine + end - 1);
            start = end;
        }
    }
}
