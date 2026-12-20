using System.Text.Json.Nodes;
using System.Windows;

namespace Vaw.Setup;

public partial class MainWindow
{
    private string runtimeVersion = "";

    private bool CanPreviewRemoval(Installation? item) => fresh && !inspectionOnly &&
        item is { IsMember: false, State: "resolved" or "broken" or "deleted" or "deleting" };

    private bool HasUpdate(Installation? item) => fresh && !inspectionOnly &&
        item is { State: "resolved" or "broken" } &&
        Version.TryParse(item.Version, out var installed) && Version.TryParse(runtimeVersion, out var source) &&
        source > installed;

    private void UpdateMaintenanceActions(Installation? item)
    {
        RemovalActions.Visibility = CanPreviewRemoval(item) ? Visibility.Visible : Visibility.Collapsed;
        UninstallButton.IsEnabled = item?.State != "deleted";
        bool update = HasUpdate(item);
        InstallationUpdate.Visibility = update ? Visibility.Visible : Visibility.Collapsed;
        UpdateVersions.Text = update ? $"VAW {item!.Version}   →   {runtimeVersion}" : "";
    }

    private static string UninstallImpact(bool permanent) => permanent
        ? "Permanent uninstall deletes the entire .governance folder, including files tracked by Git. VAW cannot undo this."
        : "Uninstall keeps the .governance folder and removes VAW packages and managed registration files.";

    private static string RemovalSummary(Installation item, JsonObject plan, bool permanent)
    {
        var lines = new List<string> { item.Root, "", UninstallImpact(permanent) };
        void AddPaths(string title, string key)
        {
            var paths = plan.Strings(key).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
            if (paths.Length == 0) return;
            lines.Add("");
            lines.Add(title);
            lines.AddRange(paths);
        }
        AddPaths("Managed packages", "packagePaths");
        AddPaths("Managed files", "managedFiles");
        AddPaths("Registries (owned entries only)", "registryPaths");
        AddPaths("Dedicated generations", "purgeDirectories");
        return string.Join(Environment.NewLine, lines);
    }

    private async void ReviewUpdate_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } item || !HasUpdate(item)) return;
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
                if (dialog.ShowDialog() != true || !dialog.CanApply || !HasUpdate(item) || Selected != item) return;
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
