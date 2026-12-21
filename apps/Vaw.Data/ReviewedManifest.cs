using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Vaw.Data;

// A review supplies the selection. Only the installed definition can supply
// checkout paths. No manifest or other file is written to a source checkout.
public static class ReviewedManifest
{
    private sealed record Review(string Installation, Member[] Scopes, Pin[] Pins);
    private sealed record Pin(bool Matches);
    private sealed record Member(string Id, string Folder, string Revision, string State, string StatusHash,
        string ManifestHash, int Entries, Dictionary<string, string> Hashes);

    public static SearchScope[] Load(InstanceDefinition definition, string reviewFolder)
    {
        var spec = definition.Checked();
        if (spec.Kind == "global" || spec.Scopes.Length == 0)
            throw new InvalidDataException("A document review requires a local installation with registered scopes.");
        string folder = RecoveryFiles.Folder(reviewFolder);
        // The review also contains inventory and rehearsal measurements. Consume
        // only the authorization fields and keep strict manifest parsing below.
        var options = new JsonSerializerOptions(SearchScope.Options) { UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip };
        var review = JsonSerializer.Deserialize<Review>(SearchScope.ReadBytes(folder, "review.json"), options)
            ?? throw new InvalidDataException("Missing document review.");
        if (review.Installation != spec.Id || review.Scopes.Length != spec.Scopes.Length ||
            review.Pins.Any(p => p == null || !p.Matches))
            throw new InvalidDataException("The review does not cover the current installation and its catalog pins.");

        var bindings = spec.Scopes.ToDictionary(s => s.Id, StringComparer.Ordinal);
        var folders = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = new List<SearchScope>();
        foreach (var item in review.Scopes)
        {
            if (item == null || !bindings.Remove(item.Id, out var binding) || !folders.Add(item.Folder))
                throw new InvalidDataException("Unexpected or repeated document scope.");
            RecoveryFiles.CheckName(item.Folder);
            string staging = RecoveryFiles.Folder(Path.Combine(folder, item.Folder));
            var scope = SearchScope.LoadWorkspace(staging, item.Revision, item.State, item.ManifestHash);
            if (scope.Id != binding.Id || scope.Repository != binding.Repository ||
                scope.Sources.Length != item.Entries || item.Entries == 0 ||
                scope.Sources.Any(s => !item.Hashes.ContainsKey(s.Path)))
                throw new InvalidDataException("The selected documents do not match the reviewed repository.");

            // Verify every input to the review, including the checker and registry.
            // Pointer bodies never enter the index. The regular source reader
            // checks the approved bytes again during refresh and retrieval.
            foreach (var (relative, digest) in item.Hashes)
            {
                if (string.IsNullOrEmpty(digest)) throw new InvalidDataException("Missing source digest.");
                // An installed review retains only the selection and its digests.
                // The disposable rehearsal copy is never a source of authority.
                SearchScope.ReadBytes(binding.Root, relative, digest);
            }
            CheckRevision(binding.Root, item);
            result.Add(scope with { Root = binding.Root, ReviewedHashes = item.Hashes });
        }
        return [.. result];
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
