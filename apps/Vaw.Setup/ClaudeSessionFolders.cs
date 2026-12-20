using System.IO;
using System.Text.Json;

namespace Vaw.Setup;

internal static class ClaudeSessionFolders
{
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;

    // Adding a child of the active cwd in Claude Desktop inserts a prompt
    // attachment. Only independent folders need a session permission.
    internal static string[] Missing(string root, string[] expected, string[] current)
    {
        var wanted = expected.ToHashSet(Paths);
        if (!current.Contains(root, Paths) || !wanted.Contains(root) || !wanted.IsSupersetOf(current))
            throw new InvalidOperationException("Check the Claude starting folder and session folders.");
        return expected.Except(current, Paths).Where(path => !InsideWorkingDirectory(root, path)).ToArray();
    }

    private static bool InsideWorkingDirectory(string root, string path)
    {
        string relative = Path.GetRelativePath(root, path);
        if (Path.IsPathRooted(relative) || relative == ".." ||
            relative.StartsWith($"..{Path.DirectorySeparatorChar}", StringComparison.Ordinal)) return false;

        // A junction or symlink can point outside the apparent workspace.
        for (var directory = new DirectoryInfo(path); directory != null; directory = directory.Parent)
        {
            if (!directory.Exists || directory.Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw new InvalidOperationException("Cannot verify a missing or linked workspace folder.");
            if (Paths.Equals(directory.FullName, Path.TrimEndingDirectorySeparator(root))) return true;
        }
        throw new InvalidOperationException("Cannot verify the workspace folder.");
    }

    internal static string[]? Read(Guid session, string root)
    {
        try
        {
            var matches = SessionFiles($"local_{session:D}.json").Distinct(Paths).Take(2).ToArray();
            if (matches.Length == 0) return null;
            if (matches.Length != 1)
                throw new InvalidOperationException("Multiple Claude Desktop records match this session.");

            using var stream = File.Open(matches[0], FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var document = JsonDocument.Parse(stream, new JsonDocumentOptions { AllowDuplicateProperties = false });
            return Parse(document.RootElement, session, root);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            // Claude can be replacing the session file. Never expose its contents in diagnostics.
            return null;
        }
    }

    private static IEnumerable<string> SessionFiles(string name)
    {
        static bool Regular(DirectoryInfo directory) =>
            (directory.Parent is not { } parent || Regular(parent)) &&
            directory.Exists && !directory.Attributes.HasFlag(FileAttributes.ReparsePoint);

        static IEnumerable<DirectoryInfo> Children(DirectoryInfo directory, string pattern = "*") =>
            Regular(directory) ? directory.EnumerateDirectories(pattern)
                .Where(child => !child.Attributes.HasFlag(FileAttributes.ReparsePoint)) : [];

        static IEnumerable<DirectoryInfo> Profiles()
        {
            if (Environment.GetEnvironmentVariable("LOCALAPPDATA") is { } local && Path.IsPathFullyQualified(local))
                foreach (var profile in Children(new DirectoryInfo(Path.Combine(local, "Claude-Data")), "claude_*"))
                    yield return profile;
            if (Environment.GetEnvironmentVariable("APPDATA") is { } roaming && Path.IsPathFullyQualified(roaming))
                yield return new DirectoryInfo(Path.Combine(roaming, "Claude"));
        }

        // Enumerate only the two account levels. Never scan session contents to find a match.
        foreach (var profile in Profiles())
        foreach (var account in Children(new DirectoryInfo(Path.Combine(profile.FullName, "claude-code-sessions"))))
        foreach (var scope in Children(account))
        {
            var file = new FileInfo(Path.Combine(scope.FullName, name));
            if (file.Exists && !file.Attributes.HasFlag(FileAttributes.ReparsePoint)) yield return file.FullName;
        }
    }

    internal static string[] Parse(JsonElement record, Guid session, string root)
    {
        if (session == Guid.Empty || Text(record, "recordKind") != "ccd" ||
            Text(record, "sessionId") != $"local_{session:D}" ||
            Text(record, "cliSessionId") != session.ToString("D"))
            throw InvalidRecord();
        var cwd = Absolute(Text(record, "cwd"));
        if (!Paths.Equals(cwd, Absolute(root)) ||
            record.TryGetProperty("originCwd", out var origin) && !Paths.Equals(Absolute(Text(origin)), cwd))
            throw InvalidRecord();

        var folders = new HashSet<string>(Paths);
        foreach (var field in new[] { "startAddedFolders", "requestedAdditionalFolders" })
            foreach (var folder in Entries(record, field))
                folders.Add(Absolute(Text(folder, "path")));
        foreach (var folder in Entries(record, "startListedFolders"))
            folders.Add(Absolute(Text(folder)));

        // Native additions are recorded as deltas, including revocations made after handoff.
        foreach (var update in Entries(record, "sessionPermissionUpdates"))
        {
            var type = Text(update, "type");
            if (type is not ("addDirectories" or "removeDirectories") || Text(update, "destination") != "session")
                continue;
            var directories = Entries(update, "directories", required: true)
                .Select(item => Absolute(Text(item))).ToHashSet(Paths);
            if (update.TryGetProperty("realPaths", out var aliases))
            {
                if (aliases.ValueKind != JsonValueKind.Object) throw InvalidRecord();
                var verified = new HashSet<string>(Paths);
                foreach (var alias in aliases.EnumerateObject())
                {
                    var path = Absolute(alias.Name);
                    if (!verified.Add(path) || !Paths.Equals(path, Absolute(Text(alias.Value)))) throw InvalidRecord();
                }
                if (!verified.SetEquals(directories)) throw InvalidRecord();
            }
            if (type == "addDirectories") folders.UnionWith(directories);
            else folders.ExceptWith(directories);
        }
        folders.Remove(cwd);
        return [cwd, .. folders];
    }

    private static IEnumerable<JsonElement> Entries(JsonElement record, string key, bool required = false)
    {
        if (!record.TryGetProperty(key, out var value))
        {
            if (required) throw InvalidRecord();
            yield break;
        }
        if (value.ValueKind != JsonValueKind.Array) throw InvalidRecord();
        foreach (var entry in value.EnumerateArray()) yield return entry;
    }

    private static string Text(JsonElement value, string? key = null)
    {
        if (key != null && (value.ValueKind != JsonValueKind.Object || !value.TryGetProperty(key, out value)))
            throw InvalidRecord();
        return value.ValueKind == JsonValueKind.String ? value.GetString()! : throw InvalidRecord();
    }

    private static string Absolute(string path)
    {
        if (!Path.IsPathFullyQualified(path) || path.Any(char.IsControl) || path.IndexOfAny(['"', '*', '?', '|', '<', '>']) >= 0 ||
            path.AsSpan(2).Contains(':') || path.StartsWith(@"\\.\", StringComparison.Ordinal))
            throw InvalidRecord();
        var full = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
        if (!Paths.Equals(full, Path.TrimEndingDirectorySeparator(path.Replace('/', '\\')))) throw InvalidRecord();
        return full;
    }

    private static InvalidOperationException InvalidRecord() =>
        new("The Claude Desktop session identity or folder metadata could not be verified.");
}
