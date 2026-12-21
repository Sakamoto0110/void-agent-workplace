using System.Runtime.CompilerServices;
using System.Text;

namespace Vaw.Data;

internal static class ContextCases
{
    private static void Check(bool ok, [CallerArgumentExpression(nameof(ok))] string? check = null)
    {
        if (!ok) throw new InvalidOperationException("Context check failed: " + check);
    }

    internal static void Run(string root)
    {
        using var store = new DataStore(Path.Combine(root, "context-db"));
        string folder = Directory.CreateDirectory(Path.Combine(root, "context-source")).FullName;
        Directory.CreateDirectory(Path.Combine(folder, "docs"));
        var doc = new SearchSource("protocol", "doc", "docs/protocol.md");
        var scope = new SearchScope("unit", "test", folder, new string('a', 40), "clean", [doc]);
        string file = Path.Combine(folder, doc.Path);
        const string body = """
            ## Recovery

            Fault scheduled at 14:00. No observation yet.

            The recovery counter reached 45.

            The next sample uses seconds.

            ## Choice

            Use the private copy. Report any change.

            ## Different

            Use a shared write.
            """;
        File.WriteAllText(file, body);
        SearchScope[] current = [scope];
        DocumentIndex.Refresh(store, current);
        var hit = DocumentIndex.Find(store, current, new("recovery")).Hits.Single();
        var parts = Passages.Extract("doc", body).ToDictionary(p => p.Anchor);
        EvidenceSelector Field(string field, string section, string text) =>
            new(field, section, SearchScope.Hash(parts[section].Text), text);
        EvidenceSelector[] rules = [
            Field("schedule", "recovery", "Fault scheduled"),
            Field("duration", "recovery", "45 seconds"),
            Field("recovered", "recovery", "Observed recovery at"),
            Field("ambiguous", "recovery", "The "),
            Field("choice", "choice", "private copy"),
            Field("conflict", "choice", "private copy"),
            Field("conflict", "different", "shared write"),
            new("stale", "choice", new string('0', 64), "private copy")
        ];
        ContextReader Reader(int bytes = 4096) => new(store, () => current, hit, rules, bytes);
        var reader = Reader();
        void Reject(string field, string reason)
        {
            var result = reader.Read([field]);
            Check(result.Status == reason && result.Payload.Length == 0);
        }

        Reject("duration", "missing");
        Reject("recovered", "missing");
        Reject("ambiguous", "ambiguous");
        Reject("conflict", "conflict");
        Reject("stale", "stale");
        Check(reader.Read(["schedule", "recovered"]) is { Status: "missing", Payload.Length: 0, RemainingBytes: 4096 });
        var delivered = reader.Read(["schedule"]);
        Check(delivered.Available && delivered.Payload.Contains("No observation yet.") &&
            !delivered.Payload.Contains("counter") && delivered.Payload.Contains("L3-3"));
        int size = Encoding.UTF8.GetByteCount(delivered.Payload);
        Check(delivered.RemainingBytes == 4096 - size);
        var exact = Reader(size);
        Check(exact.Read(["schedule"]) is { RemainingBytes: 0, Available: true });
        Check(exact.Read(["choice"]) is { Status: "budget", Payload.Length: 0 });
        Check(Reader(size - 1).Read(["schedule"]) is { Status: "budget", Payload.Length: 0 });
        // The same reader survives authorization, inventory and working tree changes.
        current = [];
        Reject("schedule", "unavailable");
        current = [scope with { Sources = [] }];
        Reject("choice", "unavailable");
        current = [scope with { Revision = new string('b', 40) }];
        Reject("schedule", "stale");
        current = [scope with { State = "modified" }];
        Reject("schedule", "stale");
        current = [scope];
        File.AppendAllText(file, "\n\nA later report exists.");
        Reject("choice", "stale");
        File.WriteAllText(file, body);
        Check(reader.Read(["choice"]).Payload.Contains("Report any change."));
        DocumentIndex.Refresh(store, []);
        Reject("schedule", "stale");
        DocumentIndex.Refresh(store, current);
        File.Delete(file);
        Reject("schedule", "unavailable");
        Console.WriteLine("PASS context access, stale source, cumulative budget, conflicting records, split units and scheduled fault");
    }
}
