using System.IO;
using System.Text.Json;

namespace Vaw.Setup;

internal sealed record ClaudeEnvironment(string Id, string Name, string Root, string[] Projects);

// The Desktop UI owns this file. Only a complete read can prove that a new
// environment is needed, or that a saved one still describes the same checkout.
internal static class ClaudeEnvironmentCatalog
{
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;

    internal static ClaudeEnvironment? Find(string root, string[] projects)
    {
        try
        {
            root = ClaudeSessionFolders.Absolute(root);
            var members = projects.Select(ClaudeSessionFolders.Absolute).ToArray();
            var wanted = members.ToHashSet(Paths);
            string desired = Path.GetFileName(root);
            if (string.IsNullOrWhiteSpace(desired) || wanted.Count == 0 || wanted.Count != projects.Length ||
                wanted.Contains(root) || !ClaudeSessionFolders.Regular(new DirectoryInfo(root)) ||
                wanted.Any(path => !ClaudeSessionFolders.Regular(new DirectoryInfo(path))))
                throw new InvalidOperationException("Select distinct, existing workspace folders without links.");

            var names = new List<string>();
            var ids = new List<Guid>();
            ClaudeEnvironment? match = null;
            foreach (var profile in ClaudeSessionFolders.Profiles().DistinctBy(item => item.FullName, Paths))
            {
                using var catalog = Read(profile);
                if (catalog == null) continue;
                foreach (var account in catalog.RootElement.GetProperty("byAccount").EnumerateObject())
                foreach (var preset in account.Value.GetProperty("presets").EnumerateArray())
                {
                    string name = Text(preset.GetProperty("name"));
                    names.Add(name.Trim());
                    string id = Text(preset.GetProperty("id"));
                    bool validId = Guid.TryParseExact(id, "D", out var key) && key != Guid.Empty;
                    if (validId) ids.Add(key);

                    var target = preset.GetProperty("target");
                    if (Text(target.GetProperty("kind")) != "local" ||
                        !Paths.Equals(ClaudeSessionFolders.Absolute(Text(target.GetProperty("cwd"))), root)) continue;
                    if (!target.TryGetProperty("additionalFolders", out var folders)) continue;
                    var actual = folders.EnumerateArray().Select(item => ClaudeSessionFolders.Absolute(Text(item))).ToArray();
                    if (!wanted.SetEquals(actual)) continue;
                    if (!validId || string.IsNullOrWhiteSpace(name) || name != name.Trim() || name.Any(char.IsControl) ||
                        actual.Length != wanted.Count || match != null)
                        throw Ambiguous();
                    RequireCurrentCheckout(preset, target);
                    match = new(id, name, root, members);
                }
            }

            if (match == null)
            {
                if (names.Contains(desired, Paths))
                    throw new InvalidOperationException("A Claude environment with this workspace name already exists with different folders. Check its settings in Claude.");
                return null;
            }
            // A label is how the UI selects a preset. It must identify only the
            // verified record, even when more than one Claude account is present.
            var matchedId = Guid.ParseExact(match.Id, "D");
            if (names.Count(name => Paths.Equals(name, match.Name)) != 1 || ids.Count(id => id == matchedId) != 1)
                throw Ambiguous();
            return match;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException
            or KeyNotFoundException or ArgumentException or NotSupportedException)
        {
            // Neither parser messages nor file paths from another account belong in the UI.
            throw InvalidCatalog();
        }
    }

    internal static void Verify(ClaudeEnvironment expected)
    {
        var actual = Find(expected.Root, expected.Projects);
        if (actual == null || actual.Id != expected.Id || actual.Name != expected.Name)
            throw new InvalidOperationException("The Claude environment changed or disappeared. Verify the saved workspace in Claude.");
    }

    private static JsonDocument? Read(DirectoryInfo profile)
    {
        string path = Path.Combine(profile.FullName, "ccd-session-presets.json");
        FileAttributes attributes;
        try { attributes = File.GetAttributes(path); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return null; }
        if ((attributes & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0 ||
            !ClaudeSessionFolders.Regular(profile))
            throw InvalidCatalog();
        using var stream = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        return JsonDocument.Parse(stream, new JsonDocumentOptions { AllowDuplicateProperties = false });
    }

    private static string Text(JsonElement element) =>
        element.ValueKind == JsonValueKind.String ? element.GetString()! : throw InvalidCatalog();

    private static void RequireCurrentCheckout(JsonElement preset, JsonElement target)
    {
        // Claude omits branch selectors when using the current branches. Never
        // infer that a saved selector, even one named "main", is still current.
        static bool DisabledWorktree(JsonProperty field) =>
            field.Name is "worktree" or "useWorktree" && field.Value.ValueKind == JsonValueKind.False;
        static bool ChangesCheckout(JsonProperty field) =>
            field.Name.Contains("branch", StringComparison.OrdinalIgnoreCase) ||
            (field.Name.Contains("worktree", StringComparison.OrdinalIgnoreCase) && !DisabledWorktree(field));

        if (target.EnumerateObject().Any(field => field.Name is not ("kind" or "cwd" or "additionalFolders") &&
                !DisabledWorktree(field)) || preset.EnumerateObject().Any(ChangesCheckout) ||
            (preset.TryGetProperty("settings", out var settings) && settings.EnumerateObject().Any(ChangesCheckout)))
            throw new InvalidOperationException("The Claude environment must use current branches with worktrees off. Check its saved settings.");
    }

    private static InvalidOperationException InvalidCatalog() =>
        new("Could not verify the Claude Desktop environment catalog. Check Claude and try again.");

    private static InvalidOperationException Ambiguous() =>
        new("The saved Claude environment is ambiguous. Check the workspace folders, names and identities in Claude.");
}
