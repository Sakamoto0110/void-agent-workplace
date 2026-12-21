using System.Diagnostics;
using System.Text.Json;

namespace Vaw.Data;

// One invocation per checkout state. Only the incremental database survives
// from the previous invocation. The oracle starts empty every time.
internal static class WorkflowRun
{
    private const string Guide = "vaw::bridge-listening";
    private const string Handoff = Guide + "-handoff";
    private sealed record Step(string Stage, string Revision, string Epoch, bool Allowed,
        bool TaskAllowed, string? SectionSha256);

    internal static void Run(string directory, string questions)
    {
        var root = new DirectoryInfo(RecoveryFiles.Folder(directory));
        if (root.Parent?.FullName != Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.GetTempPath())) ||
            !root.Name.StartsWith("vaw-workflow-", StringComparison.Ordinal))
            throw new InvalidDataException("Use a disposable document workflow directory.");
        var step = JsonSerializer.Deserialize<Step>(Console.In.ReadToEnd(), SearchScope.Options)!;
        string checkout = Path.Combine(root.FullName, "checkout");
        SearchScope[] Authorized()
        {
            if (!step.Allowed) return [];
            var scope = SearchScope.Load(checkout, step.Revision, "clean");
            if (scope.Id != "vaw" || scope.Repository != "VAW") throw new InvalidDataException("Expected the VAW pilot.");
            // Restoring guide access does not implicitly renew a reviewed task.
            return [step.TaskAllowed ? scope : scope with {
                Sources = scope.Sources.Where(s => s.Kind != "handoff").ToArray()
            }];
        }

        using var fixture = JsonDocument.Parse(File.ReadAllBytes(questions));
        var question = fixture.RootElement.EnumerateArray().Single(q => q.GetProperty("id").GetString() == "stale-chat-pt");
        var query = new DocumentQuery(question.GetProperty("query").GetString()!, Limit: 5);
        var scopes = Authorized();
        using var incremental = new DataStore(Path.Combine(directory, "incremental"));
        using var oracle = new DataStore(Path.Combine(directory, "oracle-" + Guid.NewGuid().ToString("N")));
        if (incremental.Db.Value("SELECT count(*) FROM sqlite_schema WHERE name='doc_inventory'") == "1" &&
            DocumentIndex.Find(incremental, scopes, query).Hits.Any(h => h.Identity is Guide or Handoff))
            throw new InvalidDataException("The previous answer remained visible before refresh.");

        var timer = Stopwatch.StartNew();
        var delta = DocumentIndex.Refresh(incremental, scopes);
        long incrementalMs = timer.ElapsedMilliseconds;
        timer.Restart();
        var rebuilt = DocumentIndex.Refresh(oracle, scopes, full: true);
        long rebuildMs = timer.ElapsedMilliseconds;
        if (!delta.Notices.SequenceEqual(rebuilt.Notices) ||
            !Projection(incremental).SequenceEqual(Projection(oracle)))
            throw new InvalidDataException("Incremental content differs from a clean build.");
        if (step.Stage == "unrelated" && (delta.SourceReads != rebuilt.SourceReads || delta.SourceReads == 0 ||
            delta.Parsed != 0 || delta.Removed != 0 || delta.Repinned != rebuilt.Documents ||
            rebuilt.Parsed != rebuilt.Documents))
            throw new InvalidDataException("Unexpected revision-only refresh.");

        timer.Restart();
        var hits = DocumentIndex.Find(incremental, scopes, query).Hits;
        long searchMs = timer.ElapsedMilliseconds;
        if (JsonSerializer.Serialize(hits) != JsonSerializer.Serialize(DocumentIndex.Find(oracle, scopes, query).Hits))
            throw new InvalidDataException("Top five results differ from a clean build.");
        bool handoff = incremental.Db.Value("SELECT count(*) FROM doc_inventory WHERE identity=$p0", null, Handoff) == "1";
        bool expectTask = step.TaskAllowed && step.SectionSha256 != null && step.Stage != "stale";
        if (handoff != expectTask || (!step.Allowed && (delta.Documents != 0 || hits.Length != 0)))
            throw new InvalidDataException("Unexpected task or scope visibility.");

        int index = Array.FindIndex(hits, h => h.Identity == Guide &&
            h.Heading == question.GetProperty("heading").GetString() && h.Anchor == "check-the-evidence");
        object? retrieved = null;
        long? retrievalMs = null;
        if (step.SectionSha256 != null)
        {
            if (index < 0) throw new InvalidDataException("The reviewed section is absent from the top five.");
            var hit = hits[index];
            if (hit.Revision != step.Revision) throw new InvalidDataException("Unexpected source revision.");
            bool revoked = false;
            var reader = new ContextReader(incremental, () => revoked ? [] : Authorized(), hit,
                [new("delay", hit.Anchor, step.SectionSha256, "refresh delay")], 1024);
            timer.Restart();
            var evidence = reader.Read(["delay"]);
            retrievalMs = timer.ElapsedMilliseconds;
            if (!evidence.Available) throw new InvalidDataException("Missing verified delay: " + evidence.Status);
            revoked = true;
            if (reader.Read(["delay"]) is not { Available: false, Payload: "" })
                throw new InvalidDataException("A retained reader bypassed revocation.");
            retrieved = new {
                hit.Identity, source = hit.Path + "#" + hit.Anchor, hit.Revision,
                sha256 = SearchScope.Hash(SearchScope.Text(checkout, hit.Path)), step.Epoch, evidence.Payload
            };
        }
        else if (hits.Any(h => h.Identity == Guide))
            throw new InvalidDataException("Removed guide is still visible.");

        Console.WriteLine(JsonSerializer.Serialize(new {
            step.Stage, step.Revision, delta.Documents, delta.Passages, delta.SourceReads, delta.Parsed, delta.Repinned,
            delta.Removed, notices = delta.Notices.Length, fullReads = rebuilt.SourceReads, fullParsed = rebuilt.Parsed,
            incrementalMs, rebuildMs, searchMs, retrievalMs, rank = index < 0 ? (int?)null : index + 1, handoff, retrieved
        }, SearchScope.Options));
    }

    // Compare every stored field, including the FTS text. Physical row IDs
    // and generation numbers legitimately differ between these databases.
    private static IEnumerable<string> Projection(DataStore store)
    {
        using var command = store.Db.Cmd("""
            SELECT i.*,p.heading,p.anchor,p.first_line,p.last_line,p.body,p.links,p.symbol,f.heading,f.body,f.symbol
            FROM doc_inventory i LEFT JOIN doc_passage p USING(identity)
            LEFT JOIN doc_search f ON f.rowid=p.id ORDER BY i.identity,p.first_line,p.anchor,p.id
            """);
        using var reader = command.ExecuteReader();
        var row = new object[reader.FieldCount];
        while (reader.Read())
        {
            reader.GetValues(row);
            yield return JsonSerializer.Serialize(row);
        }
    }
}
