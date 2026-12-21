using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Vaw.Data;

internal static class ContextRun
{
    // The reviewed selectors are a test fixture. An arbitrary question has
    // no implicit permission to follow a reference or infer a new field.
    private const string Title = "validation-workspace-and-shared-input-contract";
    private const string IntroHash = "A85C665A7D31E97D21CF8BBA98BC2D71252B373FC5F3B1EF47F66B9AFB314F39";
    private const string SectionHash = "A70C824B0811FA1AC3873682A9548EF7D70C2C0FD819F090C3157CC2D0BC4B63";
    private const string Identity = "vaw::contract.validation-workspace.shared-input-contract";

    internal static void Run(string temp, string snapshot, string fixture)
    {
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        string folder = Path.Combine(RecoveryFiles.Folder(Path.GetFullPath(snapshot)), "sources", "vaw");
        SearchScope Scope() => SearchScope.Load(folder, SearchScope.Text(folder, "revision.txt").Trim(), "clean");
        using var store = new DataStore(Path.Combine(temp, "context-run"));
        var scope = Scope();
        if (scope.Id != "vaw" || scope.Repository != "VAW") throw new InvalidDataException("Expected the VAW pilot.");
        var inventory = DocumentIndex.Refresh(store, [scope], full: true);
        if (inventory.Notices.Length != 0) throw new InvalidDataException("Incomplete snapshot.");
        using var questions = JsonDocument.Parse(File.ReadAllBytes(fixture));
        foreach (string language in new[] { "en", "pt" })
        {
            string id = "private-test-edit-" + language;
            var question = questions.RootElement.EnumerateArray().Single(q => q.GetProperty("id").GetString() == id);
            var timer = Stopwatch.StartNew();
            var result = DocumentIndex.Find(store, [Scope()], new(question.GetProperty("query").GetString()!, Limit: 5));
            long searchMs = timer.ElapsedMilliseconds;
            int index = Array.FindIndex(result.Hits, h => h.Identity == Identity && h.Anchor == "materialization");
            if (index < 0) throw new InvalidDataException("No reviewed source in the first five for " + id);
            var selected = result.Hits[index];
            const int budget = 1600;
            var reader = new ContextReader(store, () => [Scope()], selected, [
                new("rule", "materialization", SectionHash, "Mounted and adopted files are read-only."),
                new("reason", Title, IntroHash, "must not multiply bytes"),
                new("qualification", "materialization", SectionHash, "A damaged entry is reported")
            ], budget);
            timer.Restart();
            var record = reader.Read(["rule", "reason"]);
            long recordMs = timer.ElapsedMilliseconds;
            timer.Restart();
            var more = reader.Read(["qualification"]);
            long expandMs = timer.ElapsedMilliseconds;
            if (!record.Available || !more.Available ||
                !record.Payload.Contains("private copy") || !record.Payload.Contains("evidence must report it") ||
                !record.Payload.Contains("same sealed content") || !more.Payload.Contains("not valid") ||
                record.Payload.Contains("A damaged entry") ||
                more.RemainingBytes != budget - Encoding.UTF8.GetByteCount(record.Payload + more.Payload))
                throw new InvalidDataException($"Unsupported decision for {id}: {record.Status}, {more.Status}.");
            Console.WriteLine(JsonSerializer.Serialize(new {
                id, rank = index + 1, revision = selected.Revision, path = selected.Path,
                searchMs, recordMs, expandMs, budget, remaining = more.RemainingBytes,
                record = record.Payload, expansion = more.Payload
            }, options));
        }
    }
}
