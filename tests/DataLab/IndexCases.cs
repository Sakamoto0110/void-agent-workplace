using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Vaw.Data;

public static class IndexCases
{
    public static void Run(string tempDir)
    {
        string root = Directory.CreateDirectory(Path.Combine(tempDir, "index-fixture")).FullName;
        Changes(root);
        Access(root);
        Handoff(root);
        WorkspaceLayout(root);
    }

    private static void WorkspaceLayout(string root)
    {
        var member = Member(root, "demo");
        void Manifest(string path)
        {
            Directory.CreateDirectory(Path.Combine(member.Root, "docs"));
            File.WriteAllText(Path.Combine(member.Root, "docs/search-scope.json"), JsonSerializer.Serialize(new {
                scope = member.Id, repository = member.Repository, @default = "exclude",
                sources = new[] { new { id = "plan", kind = "doc", path } }
            }));
        }
        void Refuse(Func<SearchScope> load)
        {
            try { load(); }
            catch (InvalidDataException) { return; }
            throw new InvalidOperationException("Unexpected workspace path permission.");
        }
        SearchScope Copy() => SearchScope.LoadWorkspace(member.Root, member.Revision, member.State);
        foreach (string path in new[] { "ROADMAP.md", "workplaces/demo/docs/governance/guide.md" })
        {
            Manifest(path);
            Refuse(() => SearchScope.Load(member.Root, member.Revision, member.State));
            Check(Copy().Sources.Single().Path == path);
        }
        foreach (string path in new[] { "workplaces/other/docs/guide.md", "AUTHORIZATIONS.md",
                     ".local/guide.md", "external/library/docs/README.md", "docs/private/guide.md" })
        {
            Manifest(path);
            Refuse(Copy);
        }
    }

    private static void Check(bool valid, [CallerArgumentExpression(nameof(valid))] string? label = null)
    {
        if (!valid) throw new InvalidOperationException("Document index check failed: " + label);
    }

    private static SearchScope Member(string root, string name, params SearchSource[] sources) =>
        new(name, "sample", Directory.CreateDirectory(Path.Combine(root, name)).FullName,
            new string('a', 40), "clean", sources);

    private static void Write(SearchScope member, SearchSource source, string text)
    {
        string path = Path.Combine(member.Root, source.Path);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
    }

    private static string Digest(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));

    private static SearchResults Find(DataStore store, string text, params SearchScope[] members) =>
        DocumentIndex.Find(store, members, new(text));

    private static void Changes(string root)
    {
        using var incremental = new DataStore(Path.Combine(root, "incremental"));
        using var rebuilt = new DataStore(Path.Combine(root, "rebuilt"));
        var empty = new SearchSource("blank", "doc", "docs/blank.md");
        var member = Member(root, "author", empty) with { State = "modified" };
        Write(member, empty, "");

        // Every passage contains the same query term. Distinct bodies keep all locations visible.
        SearchSource[] files = [
            new("guide", "doc", "docs/guide.md"),
            new("interface", "contract", "contracts/interface.md"),
            new("decision", "adr", "docs/decision.md"),
            new("rule", "policy", "docs/rule.md"),
            new("validation", "schema", "schemas/validation.schema.json")
        ];
        static string Body(SearchSource source, string stage)
        {
            string value = $"IndexMarker {source.Id} {stage}";
            string prefix = stage == "edited" ? "\n\n" : "";
            return prefix + (source.Kind == "schema"
                ? JsonSerializer.Serialize(new { properties = new { field = new { description = value } } })
                : $"## Location\n{value} [decision](decision.md#location)");
        }

        IndexReport Compare(SearchSource[] present, string stage, int parsed, int removed, int repinned = 0)
        {
            var update = DocumentIndex.Refresh(incremental, [member]);
            var full = DocumentIndex.Refresh(rebuilt, [member], full: true);
            Check(update.Parsed == parsed && update.Removed == removed && update.Repinned == repinned);
            Check(update.Documents == present.Length + 1 && update.Passages == present.Length);
            Check(update.SourceReads == present.Length + 1 && full.SourceReads == update.SourceReads && full.Repinned == 0);
            Check(full.Documents == update.Documents && full.Parsed == full.Documents && full.Passages == update.Passages);
            Check(update.Notices.SequenceEqual(full.Notices));
            var actual = Find(incremental, "IndexMarker", member);
            var expected = Find(rebuilt, "IndexMarker", member);
            Check(actual.Generation == update.Generation && actual.Hits.Length == present.Length);
            Check(actual.Notices.SequenceEqual(update.Notices));
            Check(JsonSerializer.Serialize(actual.Hits.OrderBy(h => h.Identity, StringComparer.Ordinal)) ==
                JsonSerializer.Serialize(expected.Hits.OrderBy(h => h.Identity, StringComparer.Ordinal)));
            foreach (var source in present)
            {
                var hit = actual.Hits.Single(h => h.Identity == "author::" + source.Id);
                bool schema = source.Kind == "schema";
                Check(hit.Path == source.Path && hit.Kind == source.Kind && hit.Scope == member.Id &&
                    hit.Repository == member.Repository && hit.Revision == member.Revision && hit.State == "modified");
                Check(hit.Anchor == (schema ? "/properties/field" : "location") &&
                    hit.Heading == (schema ? "/properties/field" : "Location"));
                Check(hit.StartLine == (stage == "edited" ? 3 : 1) && hit.EndLine == hit.StartLine + (schema ? 0 : 1));
                Check(hit.Text.Contains($"IndexMarker {source.Id} {stage}"));
                Check(incremental.Db.Value("SELECT digest FROM doc_inventory WHERE identity=$p0", null, hit.Identity)
                    == Digest(Body(source, stage)));
            }
            return update;
        }

        Check(Compare([], "", 1, 0).Notices.Length == 0);
        Check(incremental.Db.Value("SELECT digest FROM doc_inventory WHERE identity='author::blank'") == Digest(""));
        foreach (var file in files) Write(member, file, Body(file, "original"));
        member = member with { Sources = [empty, .. files] };
        long added = Compare(files, "original", 5, 0).Generation;
        Check(Compare(files, "original", 0, 0).Generation == added);

        // The only writes on a revision change are the inventory pins and generation.
        long Writes() => long.Parse(incremental.Db.Value("SELECT total_changes()")!);
        var prior = member;
        member = member with { Revision = new string('b', 40) };
        Check(Find(incremental, "IndexMarker", member).Hits.Length == 0);
        long priorWrites = Writes();
        var revised = Compare(files, "original", 0, 0, 6);
        Check(revised.Generation == added + 1 && Writes() - priorWrites == revised.Documents + 1);
        Check(Find(incremental, "IndexMarker", prior).Hits.Length == 0);
        Check(Compare(files, "original", 0, 0).Generation == revised.Generation);

        var moved = files.Select(f => f with { Path = f.Path.Replace("/", "/moved/") }).ToArray();
        foreach (var (before, after) in files.Zip(moved))
        {
            string destination = Path.Combine(member.Root, after.Path);
            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            File.Move(Path.Combine(member.Root, before.Path), destination);
        }
        member = member with { Sources = [empty, .. moved] };
        Check(Find(incremental, "IndexMarker", member).Hits.Length == 0);
        Check(Compare(moved, "original", 5, 5).Generation > revised.Generation);
        foreach (var file in moved) Write(member, file, Body(file, "edited"));
        var stale = Find(incremental, "IndexMarker", member);
        Check(stale.Hits.Length == 0 && stale.Notices.Length == 5);
        member = member with { Revision = new string('c', 40) };
        long edited = Compare(moved, "edited", 5, 5, 1).Generation;
        Check(Find(incremental, "original", member).Hits.Length == 0);

        // The first changed source is valid. The last fails after the earlier changes
        // have been applied inside the transaction. Restoring the bytes must be a no-op.
        Write(member, moved[0], "# Uncommitted\nRollbackMarker");
        Write(member, moved[^1], """{"broken":}""");
        try
        {
            DocumentIndex.Refresh(incremental, [member with { Revision = new string('d', 40) }]);
            throw new InvalidOperationException("Accepted malformed schema.");
        }
        catch (InvalidDataException) { }
        Check(Find(incremental, "IndexMarker", member) is { Hits.Length: 3 } withheld && withheld.Generation == edited);
        Write(member, moved[0], Body(moved[0], "edited"));
        Write(member, moved[^1], Body(moved[^1], "edited"));
        Check(Find(incremental, "IndexMarker", member).Hits.Length == 5);
        Check(Find(incremental, "RollbackMarker", member).Hits.Length == 0);
        Check(Compare(moved, "edited", 0, 0).Generation == edited);

        foreach (var file in moved) File.Delete(Path.Combine(member.Root, file.Path));
        Check(Find(incremental, "IndexMarker", member).Hits.Length == 0);
        var deleted = Compare([], "", 0, 5);
        Check(moved.All(file => deleted.Notices.Contains($"Missing source: author::{file.Id}")));
    }

    private static void Access(string root)
    {
        using var store = new DataStore(Path.Combine(root, "access"));
        var shared = new SearchSource("same", "doc", "docs/shared.md");
        var evidence = new SearchSource("checks", "doc", "docs/checks.md", Authority: "Test report");
        var privateFile = new SearchSource("restricted", "policy", "docs/restricted.md");
        var main = Member(root, "main", shared, evidence);
        var peer = Member(root, "peer", shared, privateFile) with { Optional = true };
        foreach (var member in new[] { main, peer }) Write(member, shared, "## Same heading\nDuplicateMarker");
        Write(peer, privateFile, "## Same heading\nRestrictedMarker");
        Write(main, evidence, """
            # Current report
            ## Check
            ValidationMarker pass. Evidence [run](a.md). Gaps none. Excludes production. Supersedes A.
            ## Check
            ValidationMarker partial. Evidence [run](b.md). Gaps Linux. Excludes release. Superseded by C.
            """);
        DocumentIndex.Refresh(store, [main, peer]);
        var duplicate = Find(store, "DuplicateMarker", main, peer).Hits.Single();
        Check(duplicate.AlsoAt.Length == 1 && new[] { duplicate.Identity, duplicate.AlsoAt[0].Identity }
            .Order(StringComparer.Ordinal).SequenceEqual(["main::same", "peer::same"]));
        var records = Find(store, "ValidationMarker", main, peer).Hits.OrderBy(h => h.StartLine).ToArray();
        Check(records.Length == 2 && records.All(h => h.Authority == "Test report" && h.Lifecycle == "current"));
        Check(records[0] is { Anchor: "check", Links: ["a.md"] } &&
            records[0].Text.Contains("pass.") && records[0].Text.Contains("Gaps none. Excludes production. Supersedes A."));
        Check(records[1] is { Anchor: "check-1", Links: ["b.md"] } &&
            records[1].Text.Contains("partial.") && records[1].Text.Contains("Gaps Linux. Excludes release. Superseded by C."));

        Check(Find(store, "RestrictedMarker", main, peer).Hits.Single().Identity == "peer::restricted");
        var limited = peer with { Sources = [shared] };
        Check(Find(store, "RestrictedMarker", main, limited).Hits.Length == 0);
        Check(Find(store, "DuplicateMarker", main).Hits.Single() is { Scope: "main", AlsoAt.Length: 0 });
        limited = limited with { Revision = new string('b', 40) };
        Check(DocumentIndex.Refresh(store, [main, limited]) is { Removed: 1, Repinned: 1, Parsed: 0, SourceReads: 3 });
        Check(Find(store, "RestrictedMarker", main, limited).Hits.Length == 0);
        peer = peer with { Revision = limited.Revision };
        Check(Find(store, "RestrictedMarker", main, peer).Hits.Length == 0);
        Check(DocumentIndex.Refresh(store, [main, peer]).Parsed == 1);

        var absent = peer with { Root = Path.Combine(root, "unavailable") };
        const string missing = "Optional scope unavailable: peer";
        void CheckMissing()
        {
            var result = Find(store, "DuplicateMarker", main, absent);
            Check(result.Notices.Contains(missing) && result.Hits.Single() is { Scope: "main", AlsoAt.Length: 0 });
            Check(Find(store, "RestrictedMarker", main, absent).Hits.Length == 0);
        }
        CheckMissing();
        var removed = DocumentIndex.Refresh(store, [main, absent]);
        Check(removed.Removed == 2 && removed.SourceReads == 2 && removed.Notices.Contains(missing));
        CheckMissing();

        // A byte-identical file from a different working state or revision is a new source pin.
        var pointer = new SearchSource("ref", "pointer", "src/main.cs", "Run(int)", "Run", Line: 12);
        var modified = main with { State = "modified", Sources = [shared, evidence, pointer] };
        var next = modified with { Revision = new string('b', 40) };
        foreach (var changed in new[] { modified, next })
        {
            var stale = Find(store, "DuplicateMarker", changed);
            Check(stale.Hits.Length == 0 && stale.Notices.Contains("Refresh required: main::same"));
            var report = DocumentIndex.Refresh(store, [changed]);
            Check(report.SourceReads == 2 && report.Documents == 3);
            Check(changed == modified ? report is { Parsed: 3, Removed: 2, Repinned: 0 }
                : report is { Parsed: 0, Removed: 0, Repinned: 3 });
            var hit = Find(store, "DuplicateMarker", changed).Hits.Single();
            Check(hit.State == changed.State && hit.Revision == changed.Revision);
        }
        var revised = next with {
            Revision = new string('c', 40),
            Sources = [shared, evidence with { Authority = "Guide" }, pointer with { Line = 19 }]
        };
        Check(DocumentIndex.Refresh(store, [revised]) is { SourceReads: 2, Repinned: 1, Parsed: 2, Removed: 2 });
        Check(Find(store, "ValidationMarker", revised).Hits is [{ Authority: "Guide" }, { Authority: "Guide" }]);
        Check(Find(store, "Run(int)", revised).Hits.Single() is { StartLine: 19, Text: "" });
    }

    private static void Handoff(string root)
    {
        using var store = new DataStore(Path.Combine(root, "handoff"));
        var guide = new SearchSource("guide", "doc", "docs/guide.md", Heading: "Read status");
        var record = new SearchSource("context", "handoff", "docs/agent/context.json", Decision: guide.Id);
        var member = Member(root, "pilot", guide, record);
        const string original = "# Guide\n**Document ID:** guide\n**Revision:** 1\n## Read status\nOldMarker";
        const string updated = "# Guide\n**Document ID:** guide\n**Revision:** 1\n## Read status\nNewMarker";
        void Pin(string text) => Write(member, record, JsonSerializer.Serialize(new {
            id = "pilot::context", revision = 1, goal = "HandoffMarker", scope = "pilot", constraints = "Read only",
            decision = new { id = "pilot::guide", revision = 1, source = "docs/guide.md#read-status", sha256 = Digest(text) },
            completed = "Read", evidence = "docs/guide.md#read-status", open = "Observation", next = "Verify"
        }));
        Write(member, guide, original.ReplaceLineEndings("\r\n"));
        Pin(original);
        Check(DocumentIndex.Refresh(store, [member]).Documents == 2);
        Check(Find(store, "HandoffMarker", member).Hits.Single() is { Kind: "handoff", Anchor: "/goal" });
        Write(member, guide, updated);
        const string stale = "Stale or invalid handoff: pilot::context";
        Check(Find(store, "HandoffMarker", member) is { Hits.Length: 0 } before && before.Notices.Contains(stale));
        Check(Find(store, "OldMarker", member).Hits.Length == 0);
        member = member with { Revision = new string('b', 40) };
        var refreshed = DocumentIndex.Refresh(store, [member]);
        Check(refreshed is { SourceReads: 2, Documents: 1, Parsed: 1, Repinned: 0, Removed: 2 } &&
            refreshed.Notices.Contains(stale));
        Check(Find(store, "HandoffMarker", member) is { Hits.Length: 0 } after && after.Notices.Contains(stale));
        Check(Find(store, "NewMarker", member).Hits.Single().Identity == "pilot::guide");
        Pin(updated);
        Check(Find(store, "HandoffMarker", member).Hits.Length == 0);
        Check(DocumentIndex.Refresh(store, [member]).Parsed == 1);
        Check(Find(store, "HandoffMarker", member).Hits.Length == 1);
    }
}
