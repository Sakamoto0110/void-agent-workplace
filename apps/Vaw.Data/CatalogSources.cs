using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Vaw.Data;

// Read only the selected runtime's authored definitions and registered receipts.
// Paths in those receipts are references to verify, never arbitrary files to index.
internal sealed class CatalogSources
{
    private readonly Dictionary<Catalogs.Key, string?> entries = new();
    internal int MissingIndexes { get; private set; }
    private static readonly StringComparison Paths = OperatingSystem.IsWindows()
        ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;

    internal Dictionary<Catalogs.Key, string?> Read(string runtime)
    {
        runtime = Absolute(runtime);
        if (!Directory.Exists(runtime)) throw new DirectoryNotFoundException("Runtime unavailable.");
        try
        {
            Capabilities(runtime);
            foreach (var agent in new[] { "codex", "claude" }) Skills(runtime, agent);
            Installations(runtime);
        }
        catch (Exception error) when (error is KeyNotFoundException or InvalidOperationException or ArgumentException
            or FormatException or JsonException)
        {
            throw new InvalidDataException("Malformed catalog input.");
        }
        return entries;
    }

    private JsonElement? Index(string path)
    {
        var index = Document(path);
        if (index == null) MissingIndexes++;
        else Schema(index.Value);
        return index;
    }

    private void Capabilities(string runtime)
    {
        const string source = "capabilities/registry.json";
        if (Index(Path.Combine(runtime, source)) is not { } registry) return;
        foreach (var item in registry.GetProperty("capabilities").EnumerateArray())
        {
            var hashes = new List<string?> { Digest(item) };
            foreach (var (field, folder) in new[] { ("contractPaths", "contracts"), ("schemaPaths", "schemas") })
            {
                foreach (var path in item.GetProperty(field).EnumerateArray())
                {
                    string relative = Relative(path.GetString() ?? "", folder);
                    hashes.Add(HashFile(Path.Combine(runtime, relative)));
                }
            }
            entries.Add(new("vaw", "capability", Id(item, "id"), Id(item, "version"), source), Combine(hashes));
        }
    }

    private void Skills(string runtime, string agent)
    {
        string folder = $"adapters/{agent}";
        if (Index(Path.Combine(runtime, folder, "manifest.json")) is not { } manifest) return;
        Require(Id(manifest, "agentId") == agent);
        foreach (var item in manifest.GetProperty("skills").EnumerateArray())
        {
            string path = Relative(Text(item, "path"), "skills");
            string source = $"{folder}/{path}/SKILL.md";
            // Skills and locators declare only the version of their containing schema.
            entries.Add(new("vaw", "skill", Id(item, "declaredName"), "1", source),
                Combine([Digest(item), HashFile(Path.Combine(runtime, source))]));
        }
    }

    private void Installations(string runtime)
    {
        const string source = "registry/activations.json";
        if (Index(Path.Combine(runtime, source)) is not { } index) return;
        var identities = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var registration in index.GetProperty("activations").EnumerateObject())
        {
            var entry = registration.Value;
            if (entry.TryGetProperty("deleted", out var deleted) && deleted.GetBoolean()) continue;
            string name = Identifier(registration.Name);
            string type = Id(entry, "type");
            Require(type is "project" or "workspace");
            string activation = Absolute(Text(entry, "activationPath"));
            string state = Path.GetDirectoryName(activation)!;
            string root = Path.GetFullPath(Path.Combine(state, "..", ".."));
            Require(activation.Equals(Path.Combine(root, ".governance", "state", "activation.json"), Paths));

            string installation = name;
            var hashes = new List<string?> { Digest(entry) };
            if (entry.TryGetProperty("governanceId", out var governance))
            {
                installation = governance.GetString()!;
                Require(Guid.TryParseExact(installation, "N", out _));
                var origin = Document(Path.Combine(state, "governance-origin.json"), out var originHash);
                if (origin is { } marker)
                    Require(Id(marker, "id") == name && Id(marker, "governanceId") == installation);
                hashes.Add(originHash);
            }
            Require(identities.Add(installation));
            var locator = Document(activation, out var activationHash);
            hashes.Add(activationHash);
            var digest = Combine(hashes);
            entries.Add(new(installation, "installation", name, "1", source), digest);
            if (locator is not { } record || digest == null) continue;
            Schema(record);
            Require(Id(record, "id") == name && Id(record, "type") == type);
            Require(Absolute(Text(record, "infrastructureRoot")).Equals(runtime, Paths));
            string rootField = type == "workspace" ? "workplacePath" : "projectPath";
            Require(Absolute(Text(record, rootField)).Equals(root, Paths));

            if (type == "workspace") WorkspacePackages(installation, runtime, record);
            else ProjectPackages(installation, state);
        }
    }

    private void WorkspacePackages(string installation, string runtime, JsonElement record)
    {
        if (!record.TryGetProperty("packages", out var packages)) return;
        string edition = Id(record, "artifactEdition");
        string folder = $"installations/deployments/{edition}/packages";
        foreach (var path in packages.EnumerateArray())
        {
            string root = Absolute(path.GetString()!);
            string agent = Path.GetFileName(root);
            string profile = Identifier(Path.GetFileName(Path.GetDirectoryName(root))!);
            Require(root.Equals(Path.GetFullPath(Path.Combine(runtime, folder, profile, agent)), Paths));
            Package(installation, root, $"{folder}/{profile}/{agent}", agent, profile, Id(record, "platformVersion"));
        }
    }

    private void ProjectPackages(string installation, string state)
    {
        // A registered workspace member can have just a locator and no standalone setup.
        if (Document(Path.Combine(state, "project-setup.json")) is not { } setup) return;
        foreach (var adapter in setup.GetProperty("adapters").EnumerateObject())
        {
            string agent = Identifier(adapter.Name);
            string root = Absolute(Text(adapter.Value, "destinationRoot"));
            Require(root.Equals(Path.Combine(state, "packages", agent), Paths));
            Package(installation, root, $".governance/state/packages/{agent}", agent, Id(setup, "profileId"), null);
        }
    }

    private void Package(string installation, string root, string relative, string agent, string profile, string? version)
    {
        Require(agent is "codex" or "claude");
        var manifest = Document(Path.Combine(root, "void-package.json"), out var hash);
        if (manifest is { } item)
        {
            Schema(item);
            Require(Id(item, "agentId") == agent && Id(item, "profileId") == profile);
            string actual = Id(item, "platformVersion");
            Require(version == null || version == actual);
            version = actual;
            Require(Version.TryParse(version, out var platform) && platform.Revision >= 0);
        }
        entries.Add(new(installation, "package", $"{profile}.{agent}", version ?? "unknown",
            $"{relative}/void-package.json"), hash);
    }

    private static void Require(bool valid)
    {
        if (!valid) throw new InvalidDataException("Invalid catalog source, path or identity.");
    }

    private static void Schema(JsonElement item) => Require(item.GetProperty("schemaVersion").GetInt32() == 1);
    private static string Text(JsonElement item, string field) => item.GetProperty(field).GetString()
        ?? throw new InvalidDataException("Expected catalog text.");
    private static string Id(JsonElement item, string field) => Identifier(Text(item, field));

    private static string Identifier(string value)
    {
        Require(Regex.IsMatch(value, @"\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}\z") && !value.EndsWith('.'));
        return value;
    }

    private static string Relative(string value, string folder)
    {
        Require(value.StartsWith(folder + "/", StringComparison.Ordinal));
        foreach (var part in value.Split('/')) Identifier(part);
        return value;
    }

    private static string Absolute(string value)
    {
        Require(Path.IsPathFullyQualified(value) && !value.StartsWith(@"\\") && !value.StartsWith("//"));
        string normalized = Path.TrimEndingDirectorySeparator(value.Replace(Path.AltDirectorySeparatorChar, Path.DirectorySeparatorChar));
        Require(Path.GetFullPath(value).Equals(normalized, Paths));
        var relative = normalized[Path.GetPathRoot(normalized)!.Length..];
        Require(!relative.Contains(':') && !relative.Split(Path.DirectorySeparatorChar)
            .Any(p => p.EndsWith('.') || p.EndsWith(' ')));
        return normalized;
    }

    // Refuse links at any level, including junctions. Access failures abort the whole
    // scan; only a genuinely absent file or directory may produce a missing observation.
    private static FileStream? Open(string path)
    {
        try
        {
            string current = Path.GetPathRoot(path)!;
            foreach (var part in path[current.Length..].Split(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar))
            {
                current = Path.Combine(current, part);
                Require(!File.GetAttributes(current).HasFlag(FileAttributes.ReparsePoint));
            }
            var file = File.OpenRead(path);
            if (file.Length <= 8 * 1024 * 1024) return file;
            file.Dispose();
            throw new InvalidDataException("Catalog source too large.");
        }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
    }

    private static JsonElement? Document(string path) => Document(path, out _);

    private static JsonElement? Document(string path, out string? hash)
    {
        using var file = Open(path);
        hash = null;
        if (file == null) return null;
        var bytes = new byte[checked((int)file.Length)];
        file.ReadExactly(bytes);
        hash = Convert.ToHexStringLower(SHA256.HashData(bytes));
        int start = bytes.AsSpan().StartsWith(Encoding.UTF8.Preamble) ? Encoding.UTF8.Preamble.Length : 0;
        using var document = JsonDocument.Parse(bytes.AsMemory(start), new JsonDocumentOptions { AllowDuplicateProperties = false });
        return document.RootElement.Clone();
    }

    private static string? HashFile(string path)
    {
        using var file = Open(path);
        return file == null ? null : Convert.ToHexStringLower(SHA256.HashData(file));
    }

    private static string Digest(JsonElement value) => Hash(value.GetRawText());
    private static string Hash(string value) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
    private static string? Combine(List<string?> hashes) => hashes.Contains(null) ? null : Hash(string.Concat(hashes));
}
