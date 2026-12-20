using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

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

    private Window UninstallPreview(Installation item, bool permanent)
    {
        string action = permanent ? "Permanent uninstall" : "Uninstall";
        var window = Dialogs.WindowFor(this, $"{action}  ·  {item.Id}", 560, permanent ? 365 : 330);
        var root = new DockPanel { Margin = new Thickness(20) };
        var buttons = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        var previewButton = new Button { Content = "View preview" };
        previewButton.Click += (_, _) => window.DialogResult = true;
        buttons.Children.Add(new Button { Content = "Cancel", IsCancel = true, IsDefault = true });
        buttons.Children.Add(previewButton);
        DockPanel.SetDock(buttons, Dock.Bottom);
        root.Children.Add(buttons);
        var body = new StackPanel();
        body.Children.Add(new TextBlock { Text = $"Preview {action.ToLowerInvariant()} for {item.Id}?",
            FontSize = 20, FontWeight = FontWeights.SemiBold });
        body.Children.Add(new TextBlock { Text = permanent ? System.IO.Path.Combine(item.Root, ".governance") : item.Root,
            Style = (Style)FindResource("MutedText"), Margin = new Thickness(0, 5, 0, 16) });
        if (permanent)
            body.Children.Add(new TextBlock { Text = "Permanent deletion cannot be undone.", Foreground = (Brush)FindResource("Error"),
                FontSize = 17, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 6) });
        body.Children.Add(new TextBlock { Text = UninstallImpact(permanent) });
        body.Children.Add(new TextBlock { Text = "This preview makes no changes. Uninstall is suspended during stabilization.",
            Margin = new Thickness(0, 12, 0, 10), Foreground = (Brush)FindResource("Warning") });
        root.Children.Add(new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        window.Content = root;
        return window;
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
