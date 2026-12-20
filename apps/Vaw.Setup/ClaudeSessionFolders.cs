using System.IO;
using System.Text.Json;

namespace Vaw.Setup;

internal sealed record ClaudeFolderReport(string Summary, string Details, bool Warning = false)
{
    internal DateTimeOffset Observed { get; } = DateTimeOffset.Now;
}

internal static partial class ClaudeSessionFolders
{
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;

    internal static Guid? VerifyNative(Guid desktop, string root, string[] projects, string environment) =>
        CheckNative(desktop, null, root, projects, environment).CliId;

    internal static ClaudeFolderReport InspectNative(Guid desktop, Guid cliId, string root, string[] projects, string environment) =>
        CheckNative(desktop, cliId, root, projects, environment).Report;

    private sealed record NativeFolders(Guid CliId, string[] Folders);

    // A native environment must list every repository explicitly, even inside the
    // workspace. Only report paths from the trusted pairing, never unknown additions.
    private static (Guid? CliId, ClaudeFolderReport Report) CheckNative(Guid desktop, Guid? expectedCli,
        string root, string[] projects, string environment)
    {
        try
        {
            root = Absolute(root);
            var wanted = projects.Select(Absolute).ToHashSet(Paths);
            if (wanted.Count == 0 || wanted.Count != projects.Length || wanted.Contains(root) ||
                !Regular(new DirectoryInfo(root)) || wanted.Any(path => !Regular(new DirectoryInfo(path))))
                throw InvalidRecord();

            var session = ReadRecord(desktop, record =>
            {
                if (!Guid.TryParseExact(environment, "D", out var id) || id == Guid.Empty ||
                    Text(record, "startedFromEnvironmentId") != environment ||
                    !Guid.TryParseExact(Text(record, "cliSessionId"), "D", out var cli) || cli == Guid.Empty ||
                    (expectedCli.HasValue && expectedCli != cli) || !Paths.Equals(Absolute(Text(record, "originCwd")), root))
                    throw InvalidRecord();
                // A request to add a directory does not establish that Desktop granted it.
                var folders = ParseFolders(record, desktop, native: true);
                if (!Paths.Equals(folders[0], root)) throw InvalidRecord();
                return new NativeFolders(cli, folders);
            });
            if (session == null)
                return (null, new("Session unavailable", "No readable local record for this Claude session.", true));

            var actual = session.Folders.Skip(1).ToHashSet(Paths);
            int missing = wanted.Count(path => !actual.Contains(path));
            int extra = actual.Count(path => !wanted.Contains(path));
            var details = new List<string> { "Saved Claude environment verified at launch", $"Starting folder  ·  {root}" };
            foreach (var path in wanted)
                details.Add($"{(actual.Contains(path) ? "Additional folder" : "Missing")}  ·  {path}");
            string summary = $"{wanted.Count - missing} of {wanted.Count} project folders";
            if (missing > 0) summary += $"  ·  {missing} missing";
            if (extra > 0) summary += $"  ·  {extra} extra";
            bool warning = missing != 0 || extra != 0;
            return (warning ? null : session.CliId, new(summary, string.Join("\n", details), warning));
        }
        catch (Exception error) when (error is InvalidOperationException or ArgumentException or IOException
            or UnauthorizedAccessException or NotSupportedException)
        {
            return (null, new("Could not verify folders", "Check the Claude session, saved environment and workspace folders.", true));
        }
    }

    // Report only the recorded folders and verified directory layout. Neither a
    // Bridge join nor a nested path proves a separate Desktop permission.
    internal static ClaudeFolderReport Inspect(Guid session, string root, string[] expected)
    {
        try
        {
            var current = Read(session, root);
            if (current == null)
                return new("Session unavailable", "No readable local record for this Claude session. Check that the saved chat still exists.", true);
            return Describe(root, expected, current);
        }
        catch (Exception error) when (error is InvalidOperationException or ArgumentException or IOException
            or UnauthorizedAccessException or NotSupportedException)
        {
            return new("Could not verify folders", "Check the session identity, starting folder and any folders outside this pairing.", true);
        }
    }

    internal static ClaudeFolderReport Describe(string root, string[] expected, string[] current)
    {
        var missing = Missing(root, expected, current).ToHashSet(Paths);
        var additional = current.ToHashSet(Paths);
        additional.Remove(root);
        var details = new List<string> { $"Starting folder  ·  {root}" };
        int nested = 0;
        foreach (var folder in expected.Where(path => !Paths.Equals(path, root)))
        {
            string state;
            if (additional.Contains(folder)) state = "Additional folder";
            else if (missing.Contains(folder)) state = "Missing";
            else
            {
                state = "Inside starting folder";
                nested++;
            }
            details.Add($"{state}  ·  {folder}");
        }
        string summary = $"{additional.Count} additional";
        if (nested > 0) summary += $"  ·  {nested} inside starting folder";
        if (missing.Count > 0) summary += $"  ·  {missing.Count} missing";
        if (expected.Length == 1) summary = "Starting folder confirmed";
        return new(summary, string.Join("\n", details), missing.Count > 0);
    }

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

    internal static string[]? Read(Guid session, string root) =>
        ReadRecord(session, record => Parse(record, session, root));

    private static T? ReadRecord<T>(Guid session, Func<JsonElement, T?> parse) where T : class
    {
        try
        {
            var matches = SessionFiles($"local_{session:D}.json").Distinct(Paths).Take(2).ToArray();
            if (matches.Length == 0) return null;
            if (matches.Length != 1)
                throw new InvalidOperationException("Multiple Claude Desktop records match this session.");

            using var stream = File.Open(matches[0], FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var document = JsonDocument.Parse(stream, new JsonDocumentOptions { AllowDuplicateProperties = false });
            return parse(document.RootElement);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            // Claude can be replacing the session file. Never expose its contents in diagnostics.
            return null;
        }
    }

    internal static bool Regular(DirectoryInfo directory) =>
        (directory.Parent is not { } parent || Regular(parent)) &&
        directory.Exists && !directory.Attributes.HasFlag(FileAttributes.ReparsePoint);

    private static IEnumerable<DirectoryInfo> Children(DirectoryInfo directory, string pattern = "*") =>
        Regular(directory) ? directory.EnumerateDirectories(pattern)
            .Where(child => !child.Attributes.HasFlag(FileAttributes.ReparsePoint)) : [];

    internal static IEnumerable<DirectoryInfo> Profiles()
    {
        if (Environment.GetEnvironmentVariable("LOCALAPPDATA") is { } local && Path.IsPathFullyQualified(local))
            foreach (var profile in Children(new DirectoryInfo(Path.Combine(local, "Claude-Data")), "claude_*"))
                yield return profile;
        if (Environment.GetEnvironmentVariable("APPDATA") is { } roaming && Path.IsPathFullyQualified(roaming))
            yield return new DirectoryInfo(Path.Combine(roaming, "Claude"));
    }

    internal static HashSet<Guid> ExistingDesktopIds()
    {
        var result = new HashSet<Guid>();
        foreach (var scope in SessionDirectories())
        foreach (var file in scope.EnumerateFiles("local_*.json"))
            if (Guid.TryParseExact(Path.GetFileNameWithoutExtension(file.Name)[6..], "D", out var id))
                result.Add(id);
        return result;
    }

    private static IEnumerable<DirectoryInfo> SessionDirectories() =>
        Profiles().SelectMany(profile => Children(new DirectoryInfo(Path.Combine(profile.FullName, "claude-code-sessions"))))
            .SelectMany(account => Children(account));

    private static IEnumerable<string> SessionFiles(string name)
    {
        // Enumerate only the two account levels. Never scan session contents to find a match.
        foreach (var scope in SessionDirectories())
        {
            var file = new FileInfo(Path.Combine(scope.FullName, name));
            if (file.Exists && !file.Attributes.HasFlag(FileAttributes.ReparsePoint)) yield return file.FullName;
        }
    }

    internal static string[] Parse(JsonElement record, Guid session, string root)
    {
        // A chat launched by Setup must still be the exact CLI session we started.
        if (Text(record, "cliSessionId") != session.ToString("D")) throw InvalidRecord();
        var folders = ParseFolders(record, session);
        if (!Paths.Equals(folders[0], Absolute(root))) throw InvalidRecord();
        return folders;
    }

    internal sealed record DesktopIdentity(Guid Session, Guid CliSession);

    internal static DesktopIdentity? Match(string conversation, IReadOnlyList<string> projects, string? workspace)
    {
        const string prefix = "https://claude.ai/epitaxy/local_";
        if (projects.Count == 0 || !conversation.StartsWith(prefix, StringComparison.Ordinal) ||
            !Guid.TryParseExact(conversation.AsSpan(prefix.Length), "D", out var session)) return null;
        try
        {
            return ReadRecord(session, record =>
            {
                // Desktop-native chats may have a separate CLI session ID. The URL
                // must match the Desktop record, and both identities can be paired.
                if (!Guid.TryParseExact(Text(record, "cliSessionId"), "D", out var cli) || cli == Guid.Empty)
                    throw InvalidRecord();
                var folders = ParseFolders(record, session);
                foreach (var folder in folders)
                {
                    if (!projects.Contains(folder, Paths) && !Paths.Equals(folder, workspace)) return null;
                    if (!Regular(new DirectoryInfo(folder))) return null;
                }
                return new DesktopIdentity(session, cli);
            });
        }
        catch (Exception error) when (error is InvalidOperationException or ArgumentException or NotSupportedException)
        {
            // An unrelated or ambiguous session must not hide other verified chats.
            return null;
        }
    }

    private static string[] ParseFolders(JsonElement record, Guid session, bool native = false)
    {
        if (session == Guid.Empty || Text(record, "recordKind") != "ccd" ||
            Text(record, "sessionId") != $"local_{session:D}")
            throw InvalidRecord();
        var cwd = Absolute(Text(record, "cwd"));
        if (record.TryGetProperty("originCwd", out var origin) && !Paths.Equals(Absolute(Text(origin)), cwd))
            throw InvalidRecord();

        var folders = new HashSet<string>(Paths);
        foreach (var folder in Entries(record, "startAddedFolders"))
            folders.Add(Absolute(Text(folder, "path")));
        if (native)
        {
            if (!folders.SetEquals(Entries(record, "startListedFolders").Select(item => Absolute(Text(item)))))
                throw InvalidRecord();
        }
        else
        {
            foreach (var folder in Entries(record, "requestedAdditionalFolders"))
                folders.Add(Absolute(Text(folder, "path")));
            foreach (var folder in Entries(record, "startListedFolders"))
                folders.Add(Absolute(Text(folder)));
        }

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

    internal static string Absolute(string path)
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
