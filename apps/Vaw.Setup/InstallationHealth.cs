using System.IO;
using System.Text.Json.Nodes;
using System.Windows;

namespace Vaw.Setup;

// A check is an observation by Setup. It never changes the registration on disk.
internal sealed record InstallationFailure(DateTimeOffset CheckedAt, string Summary, string Log)
{
    public bool OnlyOlderAdapters { get; init; }
    internal static Installation Restore(Installation current, LocalSettings settings, string runtime)
    {
        if (current.State != "resolved" || !string.Equals(runtime, settings.Root, StringComparison.OrdinalIgnoreCase))
            return current;
        var previous = settings.Installations?.FirstOrDefault(row => row is { State: "broken", Failure: not null } &&
            row.Id == current.Id && row.Type == current.Type && row.OwnerId == current.OwnerId &&
            row.Version == current.Version && row.Profile == current.Profile && row.Setup == current.Setup &&
            string.Equals(row.Root, current.Root, StringComparison.OrdinalIgnoreCase) &&
            string.Equals(row.SelectionPath, current.SelectionPath, StringComparison.OrdinalIgnoreCase));
        return previous == null ? current : current with { State = "broken", Failure = previous.Failure };
    }

    internal static InstallationFailure Capture(JsonObject result)
    {
        // Save the error portion only. Successful binding and package checks
        // can include extensive inventories that do not belong in settings.
        var errors = new JsonObject();
        var labels = new List<string>();
        if (result["checks"] is JsonObject checks)
            foreach (var (name, check) in checks)
            {
                if (check.Str("state") != "broken") continue;
                errors[name] = check!.DeepClone();
                string title = name.Length == 0 ? "Check" : char.ToUpperInvariant(name[0]) + name[1..];
                labels.Add($"{title}  ·  {check.Str("status").Replace('_', ' ')}");
            }
        var log = new JsonObject
        {
            ["contractId"] = result.Str("contractId"), ["status"] = "broken",
            ["scope"] = result.Str("scope"), ["target"] = result.Str("target"), ["checks"] = errors
        };
        if (result.Str("message") is { Length: > 0 } message) log["message"] = message;
        return new(DateTimeOffset.Now, labels.Count == 0 ? "See the error log for details." : string.Join("\n", labels),
            log.Format())
        {
            OnlyOlderAdapters = errors.Count == 1 && errors["packages"].Str("status") == "installed_platform_older"
        };
    }
}

public partial class MainWindow
{
    private void ShowInstallationHealth(Installation? row)
    {
        var failure = row?.State == "broken" ? row.Failure : null;
        BrokenDetails.Visibility = failure == null ? Visibility.Collapsed : Visibility.Visible;
        FailedCheckTime.Text = failure == null ? "" : $"Check failed  ·  {failure.CheckedAt.ToLocalTime():g}";
        FailedCheckSummary.Text = failure?.Summary ?? "";
        RecheckButton.IsEnabled = fresh && failure != null;
    }

    private void ViewErrorLog_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is { State: "broken", Failure: { } failure } row)
            Dialogs.Report(this, $"{row.Id}  ·  Failed check  ·  {failure.CheckedAt.ToLocalTime():g}", failure.Log);
    }

    // A failure must be visible before the result dialog opens. Only a fresh
    // runtime listing may restore management after a successful recheck.
    private bool RecordInstallationCheck(Installation target, JsonObject result)
    {
        string status = result.Str("status");
        if (status == "tool_error") return false;
        var context = result["context"] as JsonObject;
        var identity = context?["identity"] as JsonObject;
        if (result.Str("contractId") != "void.installation-check/1" || result.Str("scope") != target.Type ||
            !string.Equals(result.Str("target"), target.Root, StringComparison.OrdinalIgnoreCase) ||
            identity.Str("id") != target.Id || (identity?.ContainsKey("ownerId") == true && identity.Str("ownerId") != target.OwnerId) ||
            status is not ("broken" or "working" or "inactive" or "paused" or "attention") ||
            settings.Installations is not { } rows || !rows.Any(row => ReferenceEquals(row, target)) ||
            !string.Equals(settings.Root, Client.Runtime, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("The check does not match this installation. Refresh the list and check again.");

        if (status != "broken")
        {
            if (target.Failure != null && !inspectionOnly && context.Str("mode") != "inspection_only")
                settings = settings with { Installations = rows.Select(row => ReferenceEquals(row, target)
                    ? row with { Failure = null } : row).ToArray() };
            return false;
        }

        var broken = target with { State = "broken", Failure = InstallationFailure.Capture(result) };
        var entries = rows.Select(row => ReferenceEquals(row, target) ? broken : row).ToArray();
        settings = settings with { Installations = entries };
        navigator.Bind(entries, target.Id);
        if (!ReferenceEquals(Selected, broken)) navigator.Select(broken);
        UpdateInstallationDetails();
        UpdateToolMenus();
        try { settings.Write(); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Status.Text = "The failed check is available for this session only. " + e.Message;
        }
        return true;
    }
}
