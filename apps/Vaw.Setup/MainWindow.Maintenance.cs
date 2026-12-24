using System.IO;
using System.Text.Json.Nodes;
using System.Windows;

namespace Vaw.Setup;

public partial class MainWindow
{
    private string runtimeVersion = "";

    private bool CanPreviewRemoval(Installation? item) => fresh && !inspectionOnly &&
        item is { IsMember: false, State: "resolved" or "broken" or "deleted" or "deleting" };

    private static bool HasWorkspaceAdapters(Installation? item) =>
        item is { Type: "workspace", IsMember: false, Setup: "selected_packages" };

    private bool CanReviewUpdate(Installation? item) => fresh && !inspectionOnly &&
        item is { State: "resolved" or "broken" } &&
        Version.TryParse(item.Version, out var installed) && Version.TryParse(runtimeVersion, out var source) &&
        (source > installed || (source == installed && HasWorkspaceAdapters(item)));

    private void UpdateMaintenanceActions(Installation? item)
    {
        RemovalActions.Visibility = CanPreviewRemoval(item) ? Visibility.Visible : Visibility.Collapsed;
        UninstallButton.IsEnabled = item?.State != "deleted";
        RemovalScope.Text = item?.Type == "workspace"
            ? "Removal includes registered member projects. Review which folders will be kept or deleted before confirming."
            : "Review the affected paths before confirming either action.";
        bool update = CanReviewUpdate(item);
        bool workspace = HasWorkspaceAdapters(item);
        InstallationUpdate.Visibility = update ? Visibility.Visible : Visibility.Collapsed;
        UpdateHeading.Text = workspace ? "Workspace adapters" : "Version update";
        InstallUpdateButton.Content = workspace ? "Check adapters" : "Review update";
        InstallUpdateButton.ToolTip = workspace
            ? "Compare installed and source revisions for all members. This check makes no changes."
            : "Compare the installed capabilities with this runtime before choosing what to add.";
        UpdateVersions.Text = !update ? "" : workspace && item!.Version == runtimeVersion
            ? $"VAW {runtimeVersion}   ·   All members" : $"VAW {item!.Version}   →   {runtimeVersion}";
    }

    private static string UninstallImpact(bool permanent) => permanent
        ? "Permanent uninstall deletes the entire .governance folder, including files tracked by Git. VAW cannot undo this."
        : "Uninstall keeps the .governance folder and removes VAW packages and managed registration files.";

    private static string ManagedPaths(JsonObject plan)
    {
        var lines = new List<string>();
        void AddPaths(string title, string key)
        {
            var paths = plan.Strings(key).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
            if (paths.Length == 0) return;
            if (lines.Count != 0) lines.Add("");
            lines.Add(title);
            lines.AddRange(paths);
        }
        AddPaths("Managed packages", "packagePaths");
        AddPaths("Managed files", "managedFiles");
        AddPaths("Managed skill links to remove (links only)", "exposureLinks");
        AddPaths("Registries (owned entries only)", "registryPaths");
        AddPaths("Registry entries kept due to conflicting revisions", "preservedRegistries");
        AddPaths("Dedicated generations", "purgeDirectories");
        return string.Join(Environment.NewLine, lines);
    }

    private static RemovalTarget[] RemovalTargets(Installation item, JsonObject plan, bool permanent)
    {
        var targets = new List<RemovalTarget>
        {
            new(item.Id, plan.Str("governancePath"), permanent ? "purge" : "delete", ManagedPaths(plan))
        };
        if (item.Type != "workspace")
        {
            if (plan["members"] is JsonArray { Count: > 0 })
                throw new InvalidOperationException("Unexpected members in a project removal plan. Refresh and try again.");
            return targets.ToArray();
        }
        if (plan["members"] is not JsonArray members)
            throw new InvalidOperationException("This runtime cannot preview workspace members. Update the runtime before uninstalling.");

        var ids = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { item.Id };
        var roots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var node in members)
        {
            string id = node.Str("id"), root = node.Str("root"), action = node.Str("action");
            string folder = Path.Combine(root, ".governance");
            if (node is not JsonObject member || string.IsNullOrWhiteSpace(id) || !ids.Add(id) ||
                !Path.IsPathFullyQualified(root) || !roots.Add(root) ||
                !string.Equals(Path.GetFullPath(root), root, StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(Path.GetDirectoryName(root), item.Root, StringComparison.OrdinalIgnoreCase) ||
                member["registered"]?.GetValue<bool>() is not bool registered ||
                (registered ? action != "delete" && !(permanent && action == "purge") : action != "detach") ||
                (registered && !string.Equals(member.Str("governancePath"), folder, StringComparison.OrdinalIgnoreCase)))
                throw new InvalidOperationException("The workspace member plan is incomplete or inconsistent. Refresh before uninstalling.");
            targets.Add(new(id, registered ? member.Str("governancePath") : folder, action, ManagedPaths(member)));
        }
        return targets.ToArray();
    }

    private static object? ConfirmedRemoval(Installation item, RemovalTarget[] targets, string token, PurgeAnswer? answer)
    {
        bool purge = targets[0].Action == "purge";
        if (purge && answer != new PurgeAnswer(item.Id, "PURGE " + item.Id, targets[0].GovernancePath)) return null;
        return new
        {
            id = item.Id, path = item.Root, purge, apply = true, confirmed = true, token,
            phrase = answer?.Phrase ?? "", confirmedPath = answer?.ConfirmedPath ?? "",
            reviewedMemberIds = targets.Skip(1).Select(t => t.Id).ToArray()
        };
    }

    private async void ReviewUpdate_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } item || !CanReviewUpdate(item)) return;
        await RunAsync(async () =>
        {
            string[]? choices = null;
            while (true)
            {
                var request = new JsonObject { ["id"] = item.Id, ["path"] = item.Root, ["apply"] = false };
                if (choices != null) request["additions"] = new JsonArray(choices.Select(s => (JsonNode)s).ToArray());
                var plan = await Client.RequestAsync("update", request);
                if (!IsLoaded || Selected != item) return;
                if (plan.Str("status") is not ("blocked" or "current" or "review"))
                    throw new InvalidOperationException("The runtime returned an invalid update plan.");
                var dialog = new UpdateReview(this, item, runtimeVersion, plan);
                if (dialog.ShowDialog() != true || !dialog.CanApply || !CanReviewUpdate(item) || Selected != item) return;
                choices = dialog.Choices;
                if (dialog.NeedsReview) continue;
                Status.Text = WorkingStatus;
                var result = await Client.RequestAsync("update", new
                {
                    id = item.Id, path = item.Root, apply = true, additions = choices, token = plan.Str("token")
                });
                InvalidateDiscovery();
                await RefreshAsync(item.Id);
                if (result.Str("status") != "completed")
                {
                    Status.Text = $"{item.Id}  ·  Update not applied";
                    Dialogs.Report(this, "Update not applied", result.Str("reason") is { Length: > 0 } why ? why : result.Format());
                    return;
                }
                Status.Text = $"{item.Id}  ·  Updated to VAW {plan.Str("toVersion")}";
                Dialogs.Report(this, "Update receipt", result.Format());
                return;
            }
        }, loading: true);
    }
}
