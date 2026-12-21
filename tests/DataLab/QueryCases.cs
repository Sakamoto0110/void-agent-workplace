using System.Runtime.CompilerServices;

namespace Vaw.Data;

internal static class QueryCases
{
    private static void Check(bool ok, [CallerArgumentExpression(nameof(ok))] string? condition = null)
    {
        if (!ok) throw new InvalidOperationException("Query check failed: " + condition);
    }

    internal static void Run(string root)
    {
        using var store = new DataStore(Path.Combine(root, "ranking"));
        string folder = Directory.CreateDirectory(Path.Combine(root, "query-fixture")).FullName;
        Directory.CreateDirectory(Path.Combine(folder, "docs"));
        SearchSource Doc(string id, string body, string? symbol = null, string lifecycle = "current")
        {
            string path = $"docs/{id}.md";
            File.WriteAllText(Path.Combine(folder, path), body);
            return new(id, "doc", path, symbol, symbol == null ? null : "Decision", Lifecycle: lifecycle);
        }
        static SearchSource Ref(string id, string symbol, string package = "kit", string target = "desktop") =>
            new(id, "pointer", $"src/{id}.cs", symbol, symbol, Line: 27, Package: package, Target: target);

        const string same = "# Duplicate\nMatching search phrase across projects.";
        var scope = new SearchScope("test", "fixture", folder, new string('e', 40), "clean", [
            Doc("summary", "# Reference\nbridge_connect deployment/1 deployment/99 Thing.Run(float)"),
            Doc("chosen", "# Preface\nFirst section.\n## Decision\nRecorded choice.", "test::chosen"),
            Doc("old", "# Earlier\nRetired rationale.", lifecycle: "historical"),
            Doc("copy", same), Doc("original", same),
            Doc("loose", "# Search and phrase\nPhrase here, search there."),
            Doc("coast", "# Coastal habitats\n## Nesting\nObserve the nesting season."),
            Doc("forest", "# Forest habitats\n## Nesting\nRecord the nesting season."),
            Doc("draft", "# Estimates\nWinter migration starts early.") with { Authority = "Planning or evidence" },
            Doc("rule", "# Schedule\nWinter migration starts later.") with { Authority = "Public policy" },
            Ref("tool", "bridge_connect"), Ref("release", "deployment/1"), Ref("plan", "deployment/2"),
            Ref("integer", "Thing.Run(int)"), Ref("text", "Thing.Run(string)"),
            Ref("mobile", "Thing.Run(int)", target: "mobile"), Ref("other", "Thing.Run(int)", "other")
        ]) { Glossary = new(StringComparer.OrdinalIgnoreCase) {
            ["floresta"] = "forest", ["ninho"] = "nesting", ["época"] = "season"
        } };
        DocumentIndex.Refresh(store, [scope]);
        SearchResults Find(DocumentQuery q) => DocumentIndex.Find(store, [scope], q);
        Check(Find(new("Where is bridge_connect?")).Hits.Single() is { Kind: "pointer", Text: "", StartLine: 27 });
        Check(Find(new("test::chosen")).Hits.Single().Heading == "Decision");
        Check(Find(new("test::loose")).Hits.Single().Path == "docs/loose.md");
        Check(Find(new("What about deployment/99?")).Hits.Length == 0);
        Check(Find(new("deployment/1")).Hits.Single().Identity == "test::release");
        Check(Find(new("Compare deployment/1 and deployment/2")) is { Hits.Length: 2, Notices.Length: 0 });
        Check(Find(new("Thing.Run(float)")).Hits.Length == 0);
        Check(Find(new("Thing.Run(int)", Limit: 1)) is { Hits.Length: 1, Notices.Length: 1 });
        Check(Find(new("Thing.Run(int)", "kit", "desktop", scope.Revision)).Hits.Single().Identity == "test::integer");
        Check(Find(new("Thing.Run(string)", "kit", "desktop")).Hits.Single().Identity == "test::text");
        Check(Find(new("Thing.Run(int)", Revision: new string('a', 40))).Hits.Length == 0);
        Check(Find(new("bridge_connect", Package: "unrelated")).Hits.Length == 0);
        var quoted = Find(new("\"search phrase\"")).Hits;
        Check(quoted.Length == 2 && quoted[0].Heading == "Duplicate" && quoted[0].AlsoAt.Length == 1);
        Check(quoted[0].AlsoAt[0].Path != quoted[0].Path);
        Check(Find(new("Winter migration")).Hits[0].Identity == "test::rule");
        Check(Find(new("“starts early” winter migration")).Hits[0].Identity == "test::draft");
        Check(Find(new("Forest nesting season", Limit: 1)).Hits.Single() is
            { Identity: "test::forest", Heading: "Nesting" });
        Check(Find(new("Época de ninho na floresta")).Hits[0] is { Identity: "test::forest", Heading: "Nesting" });
        // The shorter phrasing also matches the document title. Keep the relevant
        // section visible even when the query leaves out the distinguishing term.
        Check(Find(new("Ninho na floresta", Limit: 2)).Hits.Any(h =>
            h is { Identity: "test::forest", Heading: "Nesting" }));
        Check(Find(new("Época de ninho na floresta", Expand: false)).Hits.Length == 0);
        var other = scope with { Id = "empty", Sources = [] };
        Check(DocumentIndex.Find(store, [scope, other], new("Época de ninho na floresta")).Hits.Length == 0);
        Check(Find(new("retired")).Hits.Length == 0);
        Check(Find(new("retired", Historical: true)).Hits.Single().Lifecycle == "historical");
        Check(DocumentIndex.Find(store, [], new("bridge_connect")).Hits.Length == 0);
        try
        {
            DocumentIndex.Find(store, [scope], new("search"), new CancellationToken(true));
            throw new InvalidOperationException("A cancelled search returned results.");
        }
        catch (OperationCanceledException) { }
    }
}
