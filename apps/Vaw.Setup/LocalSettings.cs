using System.IO;
using System.Text.Json;

namespace Vaw.Setup;

internal sealed record Installation(string Id, string Root, string Type, string State, string Version,
    string Setup, string Profile, bool Paused, bool SkillsEnabled, string Policy = "",
    string OwnerId = "", int ChildCount = 0, string Explanation = "")
{
    public string SelectionPath { get; init; } = "";
    public InstallationFailure? Failure { get; init; }
    public bool IsMember => !string.IsNullOrEmpty(OwnerId);
    public bool HasChildren => ChildCount > 0;
    // WPF keeps selected records in a hash table while the disclosure changes.
    public override int GetHashCode() => HashCode.Combine(Id, Root);
    [System.Text.Json.Serialization.JsonIgnore]
    public bool Expanded { get; set; }
    public System.Windows.Thickness Indent => new(IsMember ? 22 : 0, 4, 0, 4);
    public string Label => HasChildren ? $"{(Expanded ? "▾" : "▸")}  {Id}  ({ChildCount})" : Id;
    public string Summary => $"{Type}  ·  {StateLabel}" + (Version.Length == 0 ? "" : $"  ·  {Version}");
    public string StateLabel => State == "broken" ? "Broken"
        : State is "deleted" or "deleting" or "error" or "activation_missing" ? State.Replace('_', ' ')
        : !SkillsEnabled ? (Paused ? "Disabled" : "Skills hidden") : Paused ? "Paused" : Setup == "incomplete" ? "Setup incomplete"
        : Setup == "workspace" ? "Via workspace" : Setup.Length == 0 ? "Registered" : "Active";

    public static Installation From(System.Text.Json.Nodes.JsonNode node) =>
        new(node.Str("id"), node.Str("root"), node.Str("type"), node.Str("status"), node.Str("platformVersion"),
            node.Str("setup"), node.Str("profileId"), node.Flag("paused"), node.Flag("skillsEnabled"), string.Join(", ", node.Strings("rules")),
            node.Str("ownerId"), node["childCount"]?.GetValue<int>() ?? 0,
            string.Join(" · ", node.Strings("reasons").Append(node.Str("message")).Where(s => s.Length > 0)))
        { SelectionPath = node.Str("selectionPath") };
}

internal sealed record LocalSettings(string Root = "", string PowerShell = "", Installation[]? Installations = null, DateTimeOffset? Checked = null)
{
    public bool DeploymentAutoRefresh { get; init; } = true;
    internal static readonly string Folder = ResolveFolder();
    private static readonly string FilePath = Path.Combine(Folder, "settings.json");

    private static string ResolveFolder()
    {
        string? selected = Environment.GetEnvironmentVariable("VAW_SETUP_SETTINGS_DIR");
        return selected is not null && Path.IsPathFullyQualified(selected) ? selected :
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VAW", "Setup");
    }

    public static LocalSettings Read()
    {
        try
        {
            return File.Exists(FilePath) ? JsonSerializer.Deserialize<LocalSettings>(File.ReadAllText(FilePath)) ?? new() : new();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
            return new();
        }
    }

    public void Write()
    {
        Directory.CreateDirectory(Folder);
        string temporary = Path.Combine(Folder, Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            File.WriteAllText(temporary, JsonSerializer.Serialize(this));
            File.Move(temporary, FilePath, overwrite: true);
        }
        finally
        {
            File.Delete(temporary);
        }
    }
}
