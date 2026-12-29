using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Vaw.Data;

// The trusted caller supplies the complete authorized selection for one store.
// No discovery by crawling, resolving a link or reading an installation registry.
public sealed record SearchSource(string Id, string Kind, string Path, string? Symbol = null, string? Heading = null,
    string? Authority = null, string Lifecycle = "current", string? Decision = null, int? Line = null,
    string? Package = null, string? Target = null)
{
    public string Audience => Kind == "handoff" ? "agent" : Kind == "pointer" ? "reference" : "human";
    public string Role => Authority ?? Kind switch {
        "handoff" => "Task context", "pointer" => "Reference", "contract" => "Contract",
        "schema" => "Validation", "adr" => "Decision", "policy" => "Public policy", _ => "Guide"
    };
}

public sealed record SearchScope(string Id, string Repository, string Root, string Revision, string State,
    SearchSource[] Sources, bool Optional = false)
{
    public Dictionary<string, string> Glossary { get; init; } = [];
    private sealed record Manifest(string Scope, string Repository, string Default, SearchSource[] Sources,
        Dictionary<string, string>? Glossary = null);
    internal static readonly JsonSerializerOptions Options = new() {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, AllowDuplicateProperties = false,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow, RespectNullableAnnotations = true,
        RespectRequiredConstructorParameters = true
    };

    // Only an explicitly reviewed migration can use native workspace paths.
    // The manifest cannot opt an ordinary VAW snapshot into this layout.
    private bool WorkspaceLayout { get; init; }
    private bool ProjectLayout { get; init; }
    internal IReadOnlyDictionary<string, string>? ReviewedHashes { get; init; }
    internal IReadOnlyDictionary<string, byte[]>? CommittedSources { get; init; }

    public static SearchScope Load(string root, string revision, string state) =>
        Load(root, revision, state, false);

    internal static SearchScope LoadWorkspace(string root, string revision, string state, string? manifestHash = null) =>
        Load(root, revision, state, true, manifestHash);

    internal static SearchScope LoadProject(string root, string revision, string state, string manifestHash) =>
        Load(root, revision, state, false, manifestHash, project: true);

    private static SearchScope Load(string root, string revision, string state, bool workspace,
        string? manifestHash = null, bool project = false)
    {
        string folder = RecoveryFiles.Folder(Path.GetFullPath(root));
        var definition = JsonSerializer.Deserialize<Manifest>(Text(folder, "docs/search-scope.json", manifestHash), Options)
            ?? throw new InvalidDataException("Missing search manifest.");
        if (definition.Default != "exclude") throw new InvalidDataException("Search requires default exclusion.");
        var scope = new SearchScope(definition.Scope, definition.Repository, folder, revision, state, definition.Sources)
        {
            Glossary = new(definition.Glossary ?? [], StringComparer.OrdinalIgnoreCase),
            WorkspaceLayout = workspace, ProjectLayout = project
        };
        scope.Validate();
        return scope;
    }

    internal void Validate()
    {
        DataStore.CheckId(Id);
        DataStore.CheckId(Repository);
        if (Glossary.Count > 512 || Glossary.Any(pair => !Regex.IsMatch(pair.Key, @"\A\p{L}{1,48}\z") ||
            !Regex.IsMatch(pair.Value, @"\A\p{L}{1,48}\z")))
            throw new InvalidDataException("Expected a bounded, single-word glossary.");
        if (!Path.IsPathFullyQualified(Root) || State is not ("clean" or "modified" or "unknown") ||
            Revision.Length is not (40 or 64) || !Revision.All(char.IsAsciiHexDigitLower))
            throw new InvalidDataException("Expected an absolute scope at a known revision.");
        var ids = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in Sources)
        {
            if (entry == null) throw new InvalidDataException("Missing source entry.");
            DataStore.CheckId(entry.Id);
            if (!ids.Add(entry.Id) || !paths.Add(entry.Path) ||
                entry.Lifecycle is not ("current" or "historical") || entry.Line is <= 0)
                throw new InvalidDataException("Invalid or duplicate source.");
            string path = entry.Path;
            if (ProjectLayout)
            {
                if (entry.Kind != "doc" || !ReviewedManifest.ProjectPaths.Contains(path, StringComparer.Ordinal))
                    throw new InvalidDataException("Expected an approved standalone document path.");
                continue;
            }
            CheckPath(path);
            bool valid = entry.Kind switch {
                "doc" or "adr" or "policy" => path.EndsWith(".md", StringComparison.Ordinal) &&
                    (path.StartsWith("docs/", StringComparison.Ordinal) || WorkspaceLayout && WorkspaceDocument(path)),
                "contract" => path.StartsWith("contracts/", StringComparison.Ordinal) && path.EndsWith(".md", StringComparison.Ordinal),
                "schema" => (path.StartsWith("schemas/", StringComparison.Ordinal) && path.EndsWith(".schema.json", StringComparison.Ordinal)) ||
                    (WorkspaceLayout && path.StartsWith("docs/schemas/", StringComparison.Ordinal) && path.EndsWith("-schema.json", StringComparison.Ordinal)),
                "handoff" => path.StartsWith("docs/agent/", StringComparison.Ordinal) &&
                    path.EndsWith(".json", StringComparison.Ordinal) && entry.Decision != null,
                "pointer" => !string.IsNullOrWhiteSpace(entry.Symbol) && !string.IsNullOrWhiteSpace(entry.Heading),
                _ => false
            };
            if (!valid) throw new InvalidDataException("Source is outside the approved document classes.");
        }
    }

    private bool WorkspaceDocument(string path)
    {
        if (path.StartsWith("Docs/", StringComparison.Ordinal)) return true;
        string prefix = $"workplaces/{Id}/";
        if (path.StartsWith(prefix, StringComparison.Ordinal))
        {
            path = path[prefix.Length..];
            if (path.StartsWith("docs/", StringComparison.Ordinal) || path.StartsWith("baseline/", StringComparison.Ordinal))
                return true;
        }
        return path is "README.md" or "DEPENDENCIES.md" or "DOCUMENTATION.md" or "FILESYSTEM.md" or
            "ROADMAP.md" or "TODO.md" or "TASKLIST.md" or "FINDINGS.md" or "ISSUES.md" or
            "VALIDATIONS.md" or "VALIDATION_REQUIREMENTS.md" or "CHANGELOG.md" ||
            path.Split('/') is ["hosts" or "samples", _, "README.md"];
    }

    private static void CheckPath(string path)
    {
        foreach (string segment in path.Split('/'))
        {
            RecoveryFiles.CheckName(segment);
            if (!Regex.IsMatch(segment, @"\A[a-zA-Z0-9_][a-zA-Z0-9_. -]*\z") ||
                segment.ToLowerInvariant() is "bin" or "obj" or "node_modules" or "vendor" or "packages" or "artifacts"
                or "cache" or "build" or "out" or "exports" or "private" or "secrets" or "measurements")
                throw new InvalidDataException("Excluded documentation path.");
        }
    }

    internal static FileStream OpenSource(string root, string relative)
    {
        CheckPath(relative);
        string file = root;
        foreach (string segment in relative.Split('/'))
        {
            file = Path.Combine(file, segment);
            if ((File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0)
                throw new InvalidDataException("Linked documentation paths are not authorized.");
        }
        var stream = File.OpenRead(file);
        try
        {
            if (stream.Length > 4 * 1024 * 1024) throw new InvalidDataException("Source exceeds the laboratory size limit.");
            return stream;
        }
        catch { stream.Dispose(); throw; }
    }

    internal Stream OpenCurrent(string folder, string path) => ProjectLayout
        ? new MemoryStream(ApprovedBlob(path), writable: false) : OpenSource(folder, path);

    internal byte[] ReadCurrent(string folder, string path) => ProjectLayout
        ? ApprovedBlob(path) : ReadBytes(folder, path, ReviewedHashes?[path]);

    private byte[] ApprovedBlob(string path)
    {
        if (CommittedSources == null || !CommittedSources.TryGetValue(path, out var bytes) ||
            ReviewedHashes == null || !ReviewedHashes.TryGetValue(path, out var digest) ||
            !Convert.ToHexString(SHA256.HashData(bytes)).Equals(digest, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Missing approved Git document.");
        return bytes;
    }

    internal static byte[] ReadBytes(string root, string relative, string? expected = null)
    {
        using var stream = OpenSource(root, relative);
        byte[] bytes = new byte[stream.Length];
        stream.ReadExactly(bytes);
        if (expected != null && !Convert.ToHexString(SHA256.HashData(bytes)).Equals(expected, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("The reviewed file has changed. Prepare a new review.");
        return bytes;
    }

    internal static string Text(string root, string relative, string? expected = null) =>
        Decode(ReadBytes(root, relative, expected));

    internal static string Decode(byte[] bytes) =>
        new UTF8Encoding(false, true).GetString(bytes).TrimStart('\uFEFF').Replace("\r\n", "\n");

    internal static string Hash(string value) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
}

internal sealed record Material(SearchScope Scope, SearchSource Source, string Text, string Digest, string Folder)
{
    internal string? RawDigest { get; init; }
    internal byte[]? Markdown { get; init; }
    internal string Key => Scope.Id + "::" + Source.Id;
    internal string Pin => PinAt(Scope.Revision);

    // Keep the original serialized field names and order for existing projections.
    internal string PinAt(string revision) => PinFor(Scope, Source, Folder, revision, Digest);

    internal static string PinFor(SearchScope scope, SearchSource source, string folder, string revision, string digest) =>
        SearchScope.Hash(JsonSerializer.Serialize(new {
            scope.Id, scope.Repository, folder, Revision = revision, scope.State, source, digest
        }));

    internal static Dictionary<string, Material> Collect(IReadOnlyList<SearchScope> authorized, List<string> notices,
        CancellationToken token) => Collect(authorized, notices, token, out _);

    internal static Dictionary<string, Material> Collect(IReadOnlyList<SearchScope> authorized, List<string> notices,
        CancellationToken token, out int sourceReads, bool retainMarkdown = false)
    {
        sourceReads = 0;
        var entries = new Dictionary<string, Material>(StringComparer.Ordinal);
        var scopes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var scope in authorized)
        {
            token.ThrowIfCancellationRequested();
            scope.Validate();
            if (!scopes.Add(scope.Id)) throw new InvalidDataException("Duplicate scope.");
            if (scope.Optional && !Directory.Exists(scope.Root))
            {
                notices.Add($"Optional scope unavailable: {scope.Id}");
                continue;
            }
            string folder = RecoveryFiles.Folder(scope.Root);
            foreach (var source in scope.Sources)
            {
                token.ThrowIfCancellationRequested();
                string text = "";
                byte[]? markdown = null;
                try
                {
                    if (source.Kind != "pointer")
                    {
                        // Check raw bytes again inside the operation. A stale review
                        // must never replace the last good projection.
                        var bytes = scope.ReadCurrent(folder, source.Path);
                        text = SearchScope.Decode(bytes);
                        if (retainMarkdown && MarkdownBlocks.Eligible(source)) markdown = bytes;
                        sourceReads++;
                    }
                }
                catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
                {
                    if (scope.ReviewedHashes != null) throw;
                    notices.Add($"Missing source: {scope.Id}::{source.Id}");
                    continue;
                }
                var candidate = new Material(scope, source, text, SearchScope.Hash(text), folder)
                {
                    RawDigest = markdown == null ? null : Convert.ToHexString(SHA256.HashData(markdown)),
                    Markdown = markdown != null && text.Contains("vaw:", StringComparison.OrdinalIgnoreCase) ? markdown : null
                };
                entries.Add(candidate.Key, candidate);
            }
        }
        foreach (var item in entries.Values.Where(e => e.Source.Kind == "handoff").ToArray())
        {
            if (!entries.TryGetValue(item.Scope.Id + "::" + item.Source.Decision, out var decision) ||
                decision.Source.Kind != "doc" || decision.Source.Lifecycle != "current" || !ValidHandoff(item, decision))
            {
                entries.Remove(item.Key);
                notices.Add($"Stale or invalid handoff: {item.Key}");
            }
        }
        return entries;
    }

    private static bool ValidHandoff(Material item, Material decision)
    {
        try
        {
            using var doc = JsonDocument.Parse(item.Text, new JsonDocumentOptions { AllowDuplicateProperties = false });
            var record = doc.RootElement;
            var pin = record.GetProperty("decision");
            string heading = decision.Source.Heading ?? "";
            string anchor = heading.ToLowerInvariant().Replace(' ', '-');
            static string Single(string text, string prefix)
            {
                var matches = text.Split('\n').Where(line => line.StartsWith(prefix, StringComparison.Ordinal)).ToArray();
                return matches.Length == 1 ? matches[0][prefix.Length..] : "";
            }
            return record.GetProperty("id").GetString() == item.Key && record.GetProperty("revision").GetInt32() > 0 &&
                new[] { "goal","scope","constraints","completed","evidence","open","next" }.All(k =>
                    !string.IsNullOrWhiteSpace(record.GetProperty(k).GetString())) &&
                pin.GetProperty("id").GetString() == decision.Key && pin.GetProperty("sha256").GetString() == decision.Digest &&
                pin.GetProperty("source").GetString() == decision.Source.Path + "#" + anchor &&
                heading.Length > 0 && decision.Text.Split('\n').Count(l => l == "## " + heading) == 1 &&
                Single(decision.Text, "**Document ID:** ") == decision.Source.Id &&
                Single(decision.Text, "**Revision:** ") == pin.GetProperty("revision").GetInt32().ToString();
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or KeyNotFoundException or FormatException)
        { return false; }
    }
}
