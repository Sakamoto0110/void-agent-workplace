using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Vaw.Data;

internal static class DocumentBlocksCases
{
    private const string RecordId = "NAV-FINDING-001";
    private static readonly SearchSource Findings = new("findings", "doc", "docs/FINDINGS.md");

    internal static void Run(string temp)
    {
        var root = Directory.CreateDirectory(Path.Combine(temp, "document-blocks")).FullName;
        Bytes(root);
        Malformed(root);
        Workspace(root);
        Manifest(root);
    }

    private static void Check(bool ok, [CallerArgumentExpression(nameof(ok))] string? expression = null)
    {
        if (!ok) throw new InvalidOperationException($"Document block check failed: {expression}");
    }

    private static void Reject(Action action)
    {
        try { action(); }
        catch (InvalidDataException) { return; }
        throw new InvalidOperationException("Expected block rejection.");
    }

    private static SearchScope Member(string root, string name, params SearchSource[] sources) =>
        new(name, "repo-" + name, Directory.CreateDirectory(Path.Combine(root, name)).FullName,
            new string('a', 40), "clean", sources);

    private static string Write(SearchScope member, SearchSource source, string text)
    {
        string file = Path.Combine(member.Root, source.Path);
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        File.WriteAllText(file, text);
        return file;
    }

    private static string Record(string id, string title, string body = "", string field = "Record ID") =>
        $"<!-- vaw:block id=\"{id}\" -->\n## {title}\n\n**{field}:** {id}\n\n{body}\n<!-- vaw:end -->";

    private static void Bytes(string root)
    {
        using var store = new DataStore(Path.Combine(root, "byte-index"));
        var scope = Member(root, "bytes", Findings);
        const string heading = "Navigation résumé 🐾";
        string sample = Record(RecordId, heading, "判定\n~~~text\n<!-- vaw:end -->\n~~~\nOnlyMarker");
        string work = Record("A.2_b", "Work", field: "Work ID");
        string prefix = "# Índice 🐈\n## Unmarked\nLegacyMarker\n" +
            "   ~~~~md\n" + sample + "\n~~~\n<!-- vaw:end -->\n~~~~\n" +
            new string((char)96, 3) + "markdown\n" + sample + "\n" + new string((char)96, 3) + "\n";
        string source = prefix + sample + "\n\n" + work;
        string file = Write(scope, Findings, source);
        BlockResult Read() => DocumentIndex.ReadBlock(store, [scope], scope.Id, RecordId);
        void Withheld()
        {
            Check(Read() is { Text: null, Pointer: null, Notices.Length: > 0 });
            Check(DocumentIndex.ListBlocks(store, [scope]) is { Blocks.Length: 0, Notices.Length: > 0 });
        }

        Withheld();
        long generation = 0;
        foreach (string newline in new[] { "\n", "\r\n" })
        foreach (string bom in new[] { "", "\uFEFF" })
        {
            string expected = sample.ReplaceLineEndings(newline);
            File.WriteAllText(file, bom + source.ReplaceLineEndings(newline));
            Withheld();
            var indexed = DocumentIndex.Refresh(store, [scope]);
            Check(indexed is { Blocks: 2, SourceReads: 1, Parsed: 1 } && indexed.Generation == ++generation);
            var result = Read();
            var pointer = result.Pointer!;
            Check(result.Notices.Length == 0 && result.Text == expected && pointer.Heading == heading);
            Check(pointer.Offset == Encoding.UTF8.GetByteCount(bom + prefix.ReplaceLineEndings(newline)));
            Check(pointer.Length == Encoding.UTF8.GetByteCount(expected));
            Check(pointer.Sha256 == Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(expected))));
            Check(Encoding.UTF8.GetString(File.ReadAllBytes(file), pointer.Offset, pointer.Length) == expected);
            Check(DocumentIndex.ListBlocks(store, [scope]).Blocks[0] == pointer);
            Check(DocumentIndex.ReadBlock(store, [scope], scope.Id, "A.2_b").Text == work.ReplaceLineEndings(newline));
            Check(DocumentIndex.Find(store, [scope], new("LegacyMarker")).Hits.Length == 1);
            Check(DocumentIndex.Refresh(store, [scope]) is { Parsed: 0 } same && same.Generation == generation);
        }

        string original = "\uFEFF" + source.ReplaceLineEndings("\r\n");
        var stamp = File.GetLastWriteTimeUtc(file);
        foreach (string changed in new[] { "X" + original, original.Replace("OnlyMarker", "ElseMarker"),
            original.Replace("LegacyMarker", "EditedMarker"), original[..^1] })
        {
            File.WriteAllText(file, changed);
            File.SetLastWriteTimeUtc(file, stamp);
            Withheld();
        }
        File.WriteAllText(file, original);
        var approved = scope with { ReviewedHashes = new Dictionary<string, string> {
            [Findings.Path] = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(file))) } };
        Check(DocumentIndex.ReadBlock(store, [approved], scope.Id, RecordId).Pointer != null);
        var revoked = approved with { ReviewedHashes = new Dictionary<string, string> { [Findings.Path] = new string('0', 64) } };
        Check(DocumentIndex.ReadBlock(store, [revoked], scope.Id, RecordId).Pointer == null);
        Reject(() => DocumentIndex.Refresh(store, [revoked]));

        int fencedOffset = Encoding.UTF8.GetByteCount(original[..original.IndexOf("<!-- vaw:block", StringComparison.Ordinal)]);
        foreach (var update in new[] { "offset=offset+1", "offset=" + fencedOffset, "length=length+1", "range_pin='bad'", "heading='bad'" })
        {
            store.Db.Exec($"UPDATE doc_block SET {update} WHERE record_id=$p0", null, RecordId);
            Withheld();
            Check(DocumentIndex.Refresh(store, [scope], full: true).Blocks == 2);
        }
        // Old derived projections still serve ordinary reads and gain byte
        // coordinates on their next explicit refresh without a schema upgrade.
        store.Db.Exec("DROP TABLE doc_block; DROP TABLE doc_block_source;");
        Withheld();
        Check(DocumentIndex.Find(store, [scope], new("LegacyMarker")).Hits.Length == 1);
        Check(DocumentIndex.Refresh(store, [scope]) is { Parsed: 1, Blocks: 2 } && Read().Pointer != null);
        var next = scope with { Revision = new string('b', 40) };
        Check(DocumentIndex.ReadBlock(store, [next], scope.Id, RecordId).Text == null);
        Check(DocumentIndex.Refresh(store, [next]) is { Parsed: 0, Repinned: 1, Blocks: 2 });
        Withheld();
        Check(DocumentIndex.ReadBlock(store, [next], scope.Id, RecordId).Pointer?.Revision == next.Revision);
        Console.WriteLine("PASS UTF-8 byte ranges, BOM, LF/CRLF, fences, same-size edits, stale coordinates, legacy refresh and revision pins");
    }

    private static void Malformed(string root)
    {
        using var store = new DataStore(Path.Combine(root, "syntax-index"));
        var scope = Member(root, "syntax", Findings);
        string valid = Record(RecordId, "Example");
        string file = Write(scope, Findings, valid);
        long generation = DocumentIndex.Refresh(store, [scope]).Generation;
        string[] invalid = [
            valid + "\n" + valid, " " + valid, valid[..^1], valid.Split("<!-- vaw:end")[0],
            "<!-- vaw:end -->", valid.Replace("## Example", "## Example\n## Second"),
            valid.Replace("## Example", "### Example"), valid.Replace("## Example", "\n## Example"),
            valid.Replace("## Example", "## Example\n##\tOther"), valid.Replace("**Record ID:** ", "**Record ID:**"),
            valid.Replace("**Record ID:", "**Other:"), valid.Replace("**Record ID:**", "**Work ID:** A\n**Record ID:**"),
            valid.Replace("**Record ID:** ", "**Record ID:** B"), valid.Replace("<!-- vaw:end", valid + "\n<!-- vaw:end"),
            valid.Replace(RecordId, "-Bad"), valid.Replace("vaw:block", "VAW:BLOCK"), valid.Replace("vaw:end", "vaw:end ")
        ];
        foreach (string text in invalid)
        {
            File.WriteAllText(file, text);
            Reject(() => DocumentIndex.Refresh(store, [scope]));
            Check(DocumentIndex.ReadBlock(store, [scope], scope.Id, RecordId).Pointer == null);
        }
        File.WriteAllText(file, valid);
        var extra = new SearchSource("other", "doc", "docs/other.md");
        Write(scope, extra, valid);
        Reject(() => DocumentIndex.Refresh(store, [scope with { Sources = [Findings, extra] }]));
        Check(DocumentIndex.Refresh(store, [scope]) is { Parsed: 0, Blocks: 1 } restored && restored.Generation == generation);
        Check(DocumentIndex.ReadBlock(store, [scope], scope.Id, RecordId).Pointer?.Offset == 0);
        Console.WriteLine($"PASS {invalid.Length} malformed or duplicate blocks and cross-file identity conflict roll back atomically");
    }

    private static void Workspace(string root)
    {
        var issue = new SearchSource("issues", "doc", "docs/ISSUES.md");
        var template = new SearchSource("example", "doc", "docs/templates/FINDINGS.md");
        var excluded = new SearchSource("draft", "doc", "docs/unfinished.md");
        var history = new SearchSource("archive", "doc", "docs/old.md", Lifecycle: "historical");
        var pointer = new SearchSource("reference", "pointer", "src/unreadable.md", "Run()", "Read");
        var first = Member(root, "alpha", Findings, template, excluded, history, pointer);
        var peer = Member(root, "beta", Findings) with { Optional = true };
        var team = Member(root, "team", issue);
        SearchScope[] all = [first, peer, team];
        string[] expected = all.Select(s => s.Id).ToArray();
        string observation = Record(RecordId, "Alpha", "See team::NAV-ISSUE-001.");
        Write(first, Findings, observation);
        string other = Write(peer, Findings, Record(RecordId, "Beta", "ConfidentialMarker"));
        Write(team, issue, Record("NAV-ISSUE-001", "Workspace integration", "Observed in alpha and beta."));
        Write(first, template, observation);
        Write(first, excluded, "**Indexing:** exclude\n" + observation);
        Write(first, history, observation);
        var spec = new InstanceDefinition("workspace", "shared", all.Select(s => new ScopeBinding(s.Id, s.Repository, s.Root)).ToArray());
        string folder = Path.Combine(root, "managed");
        using (var store = DataStore.CreateManaged(folder, spec))
        {
            Check(DocumentIndex.Refresh(store, all) is { Documents: 7, SourceReads: 6, Blocks: 3 });
            string? writes = store.Db.Value("SELECT total_changes()");
            var union = DocumentIndex.ListBlocks(store, all, expected);
            Check(union.Notices.Length == 0 && union.Blocks.Length == 3);
            Check(union.Blocks.Count(b => b.Id == RecordId) == 2);
            Check(union.Blocks.Single(b => b.Id == "NAV-ISSUE-001") is { Scope: "team", Repository: "repo-team", Identity: "team::issues" });
            Check(!JsonSerializer.Serialize(union).Contains("ConfidentialMarker"));
            Check(DocumentIndex.ReadBlock(store, all, peer.Id, RecordId).Pointer?.Heading == "Beta");
            Check(DocumentIndex.ReadBlock(store, all, first.Id, "NAV-ISSUE-001").Text == null);
            Check(DocumentIndex.ReadBlock(store, [first, team], peer.Id, RecordId).Pointer == null);
            var omitted = DocumentIndex.ListBlocks(store, [first, team], expected);
            Check(omitted.Blocks.Length == 2 && omitted.Blocks.All(b => b.Scope != peer.Id) &&
                omitted.Notices.Single().Contains("revoked: beta"));
            var partial = DocumentIndex.ListBlocks(store, [first, team]);
            Check(partial.Blocks.Length == 2 && partial.Notices.Length == 1 &&
                !JsonSerializer.Serialize(partial).Contains("beta"));
            var limited = first with { Sources = [excluded] };
            Check(DocumentIndex.ReadBlock(store, [limited], first.Id, RecordId).Text == null);
            Check(DocumentIndex.ListBlocks(store, [limited]) is { Blocks.Length: 0, Notices.Length: > 0 });
            foreach (var invalid in new[] { first with { Root = peer.Root }, first with { Repository = peer.Repository } })
            {
                Reject(() => DocumentIndex.ReadBlock(store, [invalid], first.Id, RecordId));
                Reject(() => DocumentIndex.ListBlocks(store, [invalid]));
            }
            foreach (var stale in new[] { first with { State = "modified" }, first with { Sources = [Findings with { Authority = "Other" }] } })
                Check(DocumentIndex.ReadBlock(store, [stale], first.Id, RecordId).Text == null);
            using (File.Open(other, FileMode.Open, FileAccess.Read, FileShare.None))
            {
                Check(DocumentIndex.ReadBlock(store, all, first.Id, RecordId) is { Notices.Length: 0 } r && r.Text == observation);
                Check(DocumentIndex.ListBlocks(store, all) is { Blocks.Length: 2, Notices.Length: 1 });
            }
            File.Delete(other);
            Check(DocumentIndex.ListBlocks(store, all) is { Blocks.Length: 2, Notices: ["Missing source: beta::findings"] });
            Directory.Delete(Path.GetDirectoryName(other)!);
            Directory.Delete(peer.Root);
            var missing = DocumentIndex.ListBlocks(store, all);
            Check(missing.Blocks.Length == 2 && missing.Notices.SequenceEqual(["Optional scope unavailable: beta"]));
            Check(store.Db.Value("SELECT total_changes()") == writes);
            Check(DocumentIndex.Refresh(store, [first, team]) is { Blocks: 2, Removed: 1 });
            Check(store.Db.Value("SELECT 1 FROM doc_block WHERE scope='beta'") == null);
            Write(peer, Findings, observation);
            Check(DocumentIndex.ReadBlock(store, all, peer.Id, RecordId).Text == null);
        }
        DataStore.VerifyManaged(folder, spec);
        using var router = DataStore.CreateManaged(Path.Combine(root, "router"), new("global", "global", []));
        Reject(() => DocumentIndex.ListBlocks(router, all));
        Reject(() => DocumentIndex.ReadBlock(router, all, first.Id, RecordId));
        Console.WriteLine("PASS managed workspace, two colliding findings, one issue, attributed read-only pointers, omitted, missing and revoked access");
    }

    private static void Manifest(string root)
    {
        var member = Member(root, "manifest");
        string[] files = ["FINDINGS.md", "ISSUES.md", "VALIDATIONS.md", "VALIDATION_REQUIREMENTS.md", "CHANGELOG.md"];
        var sources = files.Select((path, index) => new SearchSource("s" + index, "doc", path)).ToArray();
        void Select(SearchSource[] selection) => Write(member, new("config", "doc", "docs/search-scope.json"),
            JsonSerializer.Serialize(new { scope = member.Id, repository = member.Repository, @default = "exclude", sources = selection },
                SearchScope.Options));
        Select(sources);
        Reject(() => SearchScope.Load(member.Root, member.Revision, member.State));
        Check(SearchScope.LoadWorkspace(member.Root, member.Revision, member.State).Sources.SequenceEqual(sources));
        Select([new("private", "doc", "AUTHORIZATIONS.md")]);
        Reject(() => SearchScope.LoadWorkspace(member.Root, member.Revision, member.State));
        Console.WriteLine("PASS root document names require an explicitly reviewed workspace layout");
    }
}
