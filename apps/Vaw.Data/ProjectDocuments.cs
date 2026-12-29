using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Vaw.Data;

public static partial class ReviewedManifest
{
    internal static IReadOnlyList<string> ProjectPaths { get; } = Array.AsReadOnly<string>([
        "README.md", "ROADMAP.md", ".governance/tracking/TODO.md",
        "docs/CHANGELOG.md", "docs/FINDINGS.md", "docs/HISTORY.md", "docs/ISSUES.md",
        "docs/VALIDATIONS.md", "docs/VALIDATION_REQUIREMENTS.md"
    ]);
    private const string Tracker = ".governance/tracking/checkdocs.json";
    private const string Guide = ".governance/tracking/GUIDE.md";

    // A standalone review is a committed snapshot, independent of the index
    // and working files. No checkout, clean filter, text conversion or fetch.
    private static Process LocalGit(string root, params string[] arguments)
    {
        var start = new ProcessStartInfo("git") {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true,
            StandardOutputEncoding = new UTF8Encoding(false, true),
            ArgumentList = { "--no-optional-locks", "--no-replace-objects", "--literal-pathspecs", "-C", root }
        };
        foreach (string key in new[] { "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE",
            "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES" })
            start.Environment.Remove(key);
        start.Environment["GIT_NO_LAZY_FETCH"] = "1";
        start.Environment["GIT_ALLOW_PROTOCOL"] = "";
        foreach (string arg in arguments) start.ArgumentList.Add(arg);
        return Process.Start(start) ?? throw new IOException("Could not start the local Git reader.");
    }

    internal static void CheckCommit(string root, string revision)
    {
        using var git = LocalGit(root, "rev-parse", "--show-toplevel", "--absolute-git-dir", "HEAD");
        var lines = git.StandardOutput.ReadToEnd().TrimEnd('\n').Split('\n');
        git.WaitForExit();
        if (git.ExitCode != 0 || lines.Length != 3 || lines[2] != revision ||
            !StringComparer.OrdinalIgnoreCase.Equals(Path.GetFullPath(lines[0]), root) ||
            !StringComparer.OrdinalIgnoreCase.Equals(Path.GetFullPath(lines[1]), RecoveryFiles.Folder(Path.Combine(root, ".git"))))
            throw new InvalidDataException("Reviewed standalone repository or HEAD changed.");
    }

    private static Dictionary<string, byte[]> ReadCommit(SearchScope scope, ScopeBinding binding, Member review)
    {
        // "clean" describes the selected commit. A working tree can be dirty.
        var paths = new HashSet<string>(ProjectPaths, StringComparer.Ordinal);
        if (review.State != "clean" || !SearchScope.Hash("").Equals(review.StatusHash, StringComparison.OrdinalIgnoreCase) ||
            !paths.SetEquals(scope.Sources.Select(s => s.Path)))
            throw new InvalidDataException("Expected all committed project documents.");
        paths.Add(Tracker);
        if (review.Hashes.ContainsKey(Guide)) paths.Add(Guide);
        if (!paths.SetEquals(review.Hashes.Keys)) throw new InvalidDataException("Unexpected project review inputs.");

        CheckCommit(binding.Root, review.Revision);
        using var tree = LocalGit(binding.Root, ["ls-tree", "-l", "-z", "--full-tree", review.Revision, "--", .. paths]);
        var items = tree.StandardOutput.ReadToEnd().Split('\0', StringSplitOptions.RemoveEmptyEntries);
        tree.WaitForExit();
        if (tree.ExitCode != 0 || items.Length != paths.Count) throw new InvalidDataException("Missing project inputs.");

        var bytes = new Dictionary<string, byte[]>(StringComparer.Ordinal);
        foreach (string item in items)
        {
            var entry = item.Split('\t', 2);
            var fields = entry[0].Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (entry.Length != 2 || !paths.Remove(entry[1]) || fields is not ["100644", "blob", _, _] ||
                !int.TryParse(fields[3], out int size) || size is < 1 or > 4 * 1024 * 1024)
                throw new InvalidDataException("Expected regular, bounded committed project files.");
            using var blob = LocalGit(binding.Root, "cat-file", "blob", fields[2]);
            var raw = new byte[size];
            var stream = blob.StandardOutput.BaseStream;
            stream.ReadExactly(raw);
            if (stream.ReadByte() != -1) throw new InvalidDataException("Unexpected project blob size.");
            blob.WaitForExit();
            if (blob.ExitCode != 0 || !Convert.ToHexString(SHA256.HashData(raw))
                    .Equals(review.Hashes[entry[1]], StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("Project bytes differ from the reviewed commit.");
            bytes.Add(entry[1], raw);
        }

        using var doc = JsonDocument.Parse(SearchScope.Decode(bytes[Tracker]),
            new JsonDocumentOptions { AllowDuplicateProperties = false });
        var declared = CheckTracking(doc.RootElement, binding);
        var required = doc.RootElement.GetProperty("requiredDocuments").EnumerateArray().Select(p => p.GetString()).ToArray();
        if (!declared.SetEquals(ProjectPaths) || required.Any(path => path is not ("README.md" or Guide)) ||
            required.Contains(Guide) != bytes.ContainsKey(Guide))
            throw new InvalidDataException("Tracking requirements do not match the reviewed project.");
        foreach (var source in scope.Sources)
            CheckMetadata(source, SearchScope.Decode(bytes[source.Path]));
        bytes.Remove(Tracker);
        bytes.Remove(Guide);
        return bytes;
    }
}
