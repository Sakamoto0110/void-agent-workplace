using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Vaw.Data;

// A review supplies the selection. Only the installed definition can supply
// checkout paths. No manifest or other file is written to a source checkout.
public static partial class ReviewedManifest
{
    private sealed record Review(string Installation, Member[] Scopes, Pin[] Pins);
    private sealed record Pin(bool Matches);
    private sealed record Member(string Id, string Folder, string Revision, string State, string StatusHash,
        string ManifestHash, int Entries, Dictionary<string, string> Hashes, string? Source = null);

    public static SearchScope[] Load(InstanceDefinition definition, string reviewFolder)
    {
        var spec = definition.Checked();
        if (spec.Kind == "global" || spec.DocumentRoots.Length == 0)
            throw new InvalidDataException("A document review requires a local installation with registered scopes.");
        string folder = RecoveryFiles.Folder(reviewFolder);
        // The review also contains inventory and rehearsal measurements. Consume
        // only the authorization fields and keep strict manifest parsing below.
        var options = new JsonSerializerOptions(SearchScope.Options) { UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip };
        var review = JsonSerializer.Deserialize<Review>(SearchScope.ReadBytes(folder, "review.json"), options)
            ?? throw new InvalidDataException("Missing document review.");
        if (review.Installation != spec.Id || review.Scopes.Length != spec.DocumentRoots.Length ||
            review.Pins.Any(p => p == null || !p.Matches))
            throw new InvalidDataException("The review does not cover the current installation and its catalog pins.");

        var bindings = spec.DocumentRoots.ToDictionary(s => s.Id, StringComparer.Ordinal);
        var folders = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = new List<SearchScope>();
        foreach (var item in review.Scopes)
        {
            if (item == null || !bindings.Remove(item.Id, out var binding) || !folders.Add(item.Folder))
                throw new InvalidDataException("Unexpected or repeated document scope.");
            RecoveryFiles.CheckName(item.Folder);
            string staging = RecoveryFiles.Folder(Path.Combine(folder, item.Folder));
            bool project = spec.ProjectDocuments.Length != 0;
            if (project ? item.Source != "committed" || item.Folder != binding.Repository : item.Source == "committed")
                throw new InvalidDataException("Committed selection requires a standalone project review.");
            var scope = project ? SearchScope.LoadProject(staging, item.Revision, item.State, item.ManifestHash)
                : SearchScope.LoadWorkspace(staging, item.Revision, item.State, item.ManifestHash);
            if (scope.Id != binding.Id || scope.Repository != binding.Repository ||
                scope.Sources.Length != item.Entries || item.Entries == 0 ||
                item.Hashes.Values.Any(string.IsNullOrEmpty) ||
                scope.Sources.Any(s => !item.Hashes.ContainsKey(s.Path)))
                throw new InvalidDataException("The selected documents do not match the reviewed repository.");

            // Verify every input to the review, including the checker and registry.
            // Pointer bodies never enter the index. The regular source reader
            // checks the approved bytes again during refresh and retrieval.
            if (project)
                scope = scope with { CommittedSources = ReadCommit(scope, binding, item) };
            else if (spec.WorkspaceDocuments.Length != 0)
                CheckPack(scope, binding, item);
            else
            {
                // An installed review retains only the selection and its digests.
                // The disposable rehearsal copy is never a source of authority.
                foreach (var (relative, digest) in item.Hashes)
                    SearchScope.ReadBytes(binding.Root, relative, digest);
            }
            if (!project) CheckRevision(binding.Root, item);
            result.Add(scope with { Root = binding.Root, ReviewedHashes = item.Hashes });
        }
        return [.. result];
    }

    private static HashSet<string> CheckTracking(JsonElement root, ScopeBinding binding)
    {
        var selection = root.GetProperty("tracking");
        if (root.GetProperty("scopeId").GetString() != binding.Id ||
            !root.GetProperty("requiredDocuments").EnumerateArray().Any(p => p.GetString() == "README.md") ||
            selection.GetProperty("version").GetInt32() != 1 || !selection.GetProperty("foundation").GetBoolean())
            throw new InvalidDataException("Tracking scope or document pack version differs.");
        var kinds = new HashSet<string>(["roadmap","todo","findings","issues","requirements","validations","changelog","history"]);
        var paths = new HashSet<string>(StringComparer.Ordinal) { "README.md" };
        foreach (var item in selection.GetProperty("documents").EnumerateArray())
        {
            string path = item.GetProperty("path").GetString()!;
            string kind = item.GetProperty("kind").GetString()!;
            string name = kind == "requirements" ? "VALIDATION_REQUIREMENTS.md" : kind.ToUpperInvariant() + ".md";
            if (!kinds.Remove(kind) || Path.GetFileName(path) != name || !paths.Add(path))
                throw new InvalidDataException("Unexpected tracking item or duplicate path.");
        }
        if (kinds.Count != 0) throw new InvalidDataException("Incomplete tracking selection.");
        return paths;
    }

    // Enrollment covers the explicitly tracked documents only. A private
    // review cannot expand the roster by supplying extra source paths.
    private static void CheckPack(SearchScope scope, ScopeBinding binding, Member review)
    {
        if (review.State != "clean") throw new InvalidDataException("A workspace pack needs clean checkouts.");
        var config = review.Hashes.Keys.Single(p => p is "Docs/tracking.json" or "docs/tracking.json");
        using var doc = JsonDocument.Parse(SearchScope.ReadBytes(binding.Root, config, review.Hashes[config]),
            new JsonDocumentOptions { AllowDuplicateProperties = false });
        var paths = CheckTracking(doc.RootElement, binding);
        if (scope.Sources.Any(s => s.Kind != "doc") ||
            !paths.SetEquals(scope.Sources.Select(s => s.Path)) || !paths.Add(config) || !paths.SetEquals(review.Hashes.Keys))
            throw new InvalidDataException("The review must cover exactly the tracked document pack.");
        // Lowercase stage tags and 'S' can hide changes from Git status.
        string[] tracked = Git(binding.Root, ["ls-files", "-v", "--stage", "-z", "--", .. paths])
            .Split('\0', StringSplitOptions.RemoveEmptyEntries);
        foreach (var entry in tracked)
        {
            int split = entry.IndexOf('\t');
            if (split < 0 || !entry.StartsWith("H 100644 ", StringComparison.Ordinal) ||
                !entry[..split].EndsWith(" 0", StringComparison.Ordinal) || !paths.Remove(entry[(split + 1)..]))
                throw new InvalidDataException("Expected ordinary tracked document pack sources.");
        }
        if (paths.Count != 0) throw new InvalidDataException("Untracked document pack sources.");
        foreach (var source in scope.Sources)
            CheckMetadata(source, SearchScope.Text(binding.Root, source.Path, review.Hashes[source.Path]));
    }

    private static void CheckMetadata(SearchSource source, string contents)
    {
        var lines = contents.Split('\n');
        string Value(string field) => lines.Single(l => l.StartsWith(field, StringComparison.Ordinal))[field.Length..].Trim();
        if (Value("**Indexing:**") != "include" || Value("**Document ID:**") != source.Id ||
            Value("**Lifecycle:**") != source.Lifecycle || Value("**Authority role:**") != source.Authority ||
            lines.Any(l => l.Trim() == "**Indexing:** exclude"))
            throw new InvalidDataException("The source metadata does not authorize this document selection.");
    }

    private static void CheckRevision(string root, Member member)
    {
        string[] identity = Git(root, "rev-parse", "--show-toplevel", "HEAD").TrimEnd('\n').Split('\n');
        string status = Git(root, "status", "--porcelain=v1", "-z", "--untracked-files=normal");
        if (identity.Length != 2 || !StringComparer.OrdinalIgnoreCase.Equals(Path.GetFullPath(identity[0]), root) ||
            identity[1] != member.Revision || member.State != (status.Length == 0 ? "clean" : "modified") ||
            !SearchScope.Hash(status).Equals(member.StatusHash, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("The reviewed checkout revision or working state has changed.");
    }

    private static string Git(string root, params string[] arguments)
    {
        var start = new ProcessStartInfo("git") {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true,
            StandardOutputEncoding = new UTF8Encoding(false, true),
            ArgumentList = { "--no-optional-locks", "-C", root }
        };
        foreach (string arg in arguments) start.ArgumentList.Add(arg);
        using var process = Process.Start(start) ?? throw new IOException("Could not check the reviewed revision.");
        string output = process.StandardOutput.ReadToEnd();
        process.WaitForExit();
        if (process.ExitCode != 0) throw new InvalidDataException("Git could not verify the reviewed checkout.");
        return output;
    }
}
