using System.Diagnostics;
using System.Text.Json;

namespace Vaw.Data;

internal static class SearchRun
{
    private sealed record Question(string Id, string Pair, string Language, string Kind, string Query, string Path, string Heading);

    internal static async Task Measure(string root, string file, string destination)
    {
        byte[] bytes = File.ReadAllBytes(file);
        string digest = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(bytes));
        var questions = JsonSerializer.Deserialize<Question[]>(bytes, SearchScope.Options)!;
        if (questions.Length == 0 || questions.DistinctBy(q => q.Id).Count() != questions.Length ||
            questions.GroupBy(q => q.Pair).Any(g => !g.Select(q => q.Language).Order().SequenceEqual(["en","pt"]) ||
                g.DistinctBy(q => (q.Path, q.Heading)).Count() != 1))
            throw new InvalidDataException("Expected independent bilingual pairs with matching targets.");
        var client = new LabBrowser(root);
        List<object> results = [];
        foreach (var q in questions)
        {
            var timer = Stopwatch.StartNew();
            var view = await client.ReadAsync("global", "Documents", q.Query, CancellationToken.None);
            int Col(string col) => Array.IndexOf(view.Columns, col);
            var first = Array.FindIndex(view.Rows, r => r[Col("Path")] == q.Path && r[Col("Heading")] == q.Heading);
            var top = view.Rows.Take(5).ToArray();
            int wrong = top.Count(r => r[Col("Scope")] != "vaw");
            int duplicates = top.Length - top.DistinctBy(r => (r[Col("Heading")], r[Col("Text")])).Count();
            if (wrong > 0 || duplicates > 0 || (q.Kind == "identifier" && first != 0))
                throw new InvalidDataException($"Unexpected scope, duplicates or exact declaration rank in {q.Id}.");
            results.Add(new {
                q.Id, q.Pair, q.Language, q.Kind, rank = first < 0 ? (int?)null : first+1, hit5 = first is >= 0 and < 5,
                wrongScope = wrong, duplicates, milliseconds = timer.ElapsedMilliseconds,
                top = top.Select(r => new { path = r[Col("Path")], heading = r[Col("Heading")], location = r[Col("Location")] })
            });
            Console.WriteLine($"{q.Id,-18} {(first < 0 ? "miss" : (first+1).ToString())}  {top.FirstOrDefault()?[Col("Heading")]}");
        }
        await using var target = new FileStream(destination, FileMode.CreateNew, FileAccess.Write);
        await JsonSerializer.SerializeAsync(target, new { digest, results }, new JsonSerializerOptions(JsonSerializerDefaults.Web) { WriteIndented = true });
    }

    internal static void Prepare(string root, string checkout)
    {
        // A pinned copy only. Do not walk the checkout or copy code, registry,
        // user policies, private reports, ignored files or build directories.
        string Git(params string[] args)
        {
            var info = new ProcessStartInfo("git") {
                WorkingDirectory = checkout, UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true
            };
            info.ArgumentList.Add("--no-optional-locks");
            foreach (string arg in args) info.ArgumentList.Add(arg);
            using var process = Process.Start(info)!;
            string output = process.StandardOutput.ReadToEnd();
            process.WaitForExit();
            if (process.ExitCode != 0) throw new InvalidDataException("Could not establish the source revision.");
            return output.TrimEnd();
        }

        if (!Path.TrimEndingDirectorySeparator(checkout).Equals(Path.GetFullPath(Git("rev-parse", "--show-toplevel")),
            StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Expected a checkout root.");
        var revision = Git("rev-parse", "HEAD");
        var source = SearchScope.Load(checkout, revision, "clean");
        if (source.Id != "vaw" || source.Repository != "VAW") throw new InvalidDataException("Expected the VAW pilot.");
        const string manifest = "docs/search-scope.json";
        string[] files = [manifest, .. source.Sources.Where(d => d.Kind != "pointer").Select(d => d.Path)];
        string[] tracked = [.. files, .. source.Sources.Where(d => d.Kind == "pointer" && d.Line.HasValue).Select(d => d.Path)];
        void CheckRevision()
        {
            if (Git("rev-parse", "HEAD") != revision ||
                Git(["status", "--porcelain", "--", .. tracked]).Length != 0)
                throw new InvalidDataException("Commit the selected sources before taking a review snapshot.");
        }
        if (!Git(["ls-files", "-z", "--", .. tracked]).Split('\0', StringSplitOptions.RemoveEmptyEntries)
            .ToHashSet(StringComparer.Ordinal).SetEquals(tracked)) throw new InvalidDataException("Untracked source.");
        CheckRevision();
        BrowserCases.Populate(root);
        string copy = Path.Combine(root, "sources", "vaw");
        foreach (var relative in files)
        {
            string destination = Path.Combine(copy, relative);
            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            File.WriteAllText(destination, SearchScope.Text(checkout, relative));
        }
        CheckRevision();
        var scope = SearchScope.Load(copy, revision, "clean");
        File.WriteAllText(Path.Combine(copy, "revision.txt"), revision);
        using var store = new DataStore(Path.Combine(root, "databases"));
        var index = DocumentIndex.Refresh(store, [scope], full: true);
        if (index.Notices.Length > 0 || index.Documents != scope.Sources.Length)
            throw new InvalidDataException(string.Join(Environment.NewLine, index.Notices));
        if (DocumentIndex.Refresh(store, [scope]).Parsed != 0)
            throw new InvalidDataException("An unchanged source was reparsed.");
        var listing = DocumentIndex.ListBlocks(store, [scope]);
        if (listing.Notices.Length > 0) throw new InvalidDataException(string.Join(Environment.NewLine, listing.Notices));
        foreach (var block in listing.Blocks)
        {
            var read = DocumentIndex.ReadBlock(store, [scope], scope.Id, block.Id);
            var original = File.ReadAllBytes(Path.Combine(scope.Root, block.Path));
            if (read.Pointer != block || read.Notices.Length > 0 || read.Text == null ||
                !original.AsSpan(block.Offset, block.Length).SequenceEqual(System.Text.Encoding.UTF8.GetBytes(read.Text)))
                throw new InvalidDataException($"Document block differs from its source: {block.Id}");
        }
        Console.WriteLine(JsonSerializer.Serialize(index));
    }
}
