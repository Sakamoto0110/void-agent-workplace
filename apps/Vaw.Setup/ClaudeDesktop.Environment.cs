using System.Diagnostics;
using System.IO;
using System.Windows.Automation;

namespace Vaw.Setup;

internal sealed record ClaudeWorkspace(int ProcessId, nint Handle, ClaudeEnvironment Preset);

internal static partial class ClaudeDesktop
{
    private const string NewCodePage = "https://claude.ai/epitaxy";

    private static IEnumerable<AutomationElement> Visible(AutomationElement root, ControlType type) =>
        root.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, type))
            .Cast<AutomationElement>().Where(item => !item.Current.IsOffscreen);

    private static AutomationElement? BlankCodePage(AutomationElement window) =>
        Visible(window, ControlType.Document).SingleOrDefault(item =>
            item.TryGetCurrentPattern(ValuePattern.Pattern, out var pattern) &&
            ((ValuePattern)pattern).Current.Value == NewCodePage);

    private static AutomationElement CodeWindow(int pid, nint handle)
    {
        using var app = Process.GetProcessById(pid);
        var window = AutomationElement.FromHandle(handle);
        if (handle == 0 || !app.ProcessName.Equals("Claude", StringComparison.OrdinalIgnoreCase) ||
            window.Current.ProcessId != pid || window.Current.IsOffscreen || !window.Current.IsEnabled)
            throw new InvalidOperationException("The Claude Desktop window changed or is unavailable.");
        return window;
    }

    private static (int Pid, nint Handle)? FindBlankWindow()
    {
        var results = new List<(int, nint)>();
        foreach (var app in Process.GetProcessesByName("Claude"))
        using (app)
        {
            if (app.MainWindowHandle == 0) continue;
            var window = AutomationElement.FromHandle(app.MainWindowHandle);
            if (window.Current.ProcessId == app.Id && !window.Current.IsOffscreen &&
                window.Current.IsEnabled && BlankCodePage(window) != null)
                results.Add((app.Id, app.MainWindowHandle));
        }
        return results.Count switch
        {
            0 => null,
            1 => results[0],
            _ => throw new InvalidOperationException("Leave only one blank Claude Code window open.")
        };
    }

    private static async Task WaitForClaudeAsync(Func<bool> ready, CancellationToken token)
    {
        var watch = Stopwatch.StartNew();
        do
        {
            token.ThrowIfCancellationRequested();
            try { if (ready()) return; }
            catch (ElementNotAvailableException) { }
            await Task.Delay(150, token);
        } while (watch.Elapsed < TimeSpan.FromSeconds(8));
        throw new InvalidOperationException("Claude Desktop did not confirm the selected environment.");
    }

    private static bool Selected(AutomationElement page, string name)
    {
        var buttons = Visible(page, ControlType.Button).Select(b => b.Current.Name).ToArray();
        return buttons.Count(label => label == $"Environment: {name}" || label == $"Ambiente: {name}") == 1 &&
            buttons.Count(label => label is "Executado em: Local" or "Runs on: Local" or "Run in: Local" or "Running on: Local") == 1;
    }

    private static Composer RequireNewComposer(AutomationElement page)
    {
        if (Visible(page, ControlType.Window).Any() || FindEditor(page) is not { } composer ||
            FindButton(composer, StopNames) != null || Visible(page, ControlType.Button).Any(b =>
                b.Current.Name.StartsWith("Remove attachment", StringComparison.OrdinalIgnoreCase) ||
                b.Current.Name.StartsWith("Remover anexo", StringComparison.OrdinalIgnoreCase)))
            throw new InvalidOperationException("Open an empty local Claude Code composer without attachments.");
        return composer;
    }

    private static void ExpandEnvironmentMenu(AutomationElement control)
    {
        var menu = (ExpandCollapsePattern)control.GetCurrentPattern(ExpandCollapsePattern.Pattern);
        if (menu.Current.ExpandCollapseState == ExpandCollapseState.Collapsed) menu.Expand();
    }

    internal static async Task<ClaudeWorkspace> PrepareEnvironmentAsync(string root, string[] projects,
        bool automatic, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        var preset = ClaudeEnvironmentCatalog.Find(root, projects);
        var target = FindBlankWindow();
        if (target == null && automatic)
        {
            token.ThrowIfCancellationRequested();
            using var opened = Process.Start(new ProcessStartInfo("claude://code/new") { UseShellExecute = true });
            await WaitForClaudeAsync(() => (target = FindBlankWindow()) != null, token);
        }
        var (pid, handle) = target ?? throw new InvalidOperationException("Open a blank Claude Code session.");
        AutomationElement Page() => BlankCodePage(CodeWindow(pid, handle)) ??
            throw new InvalidOperationException("The Claude Code page changed.");
        await WaitForClaudeAsync(() => FindEditor(Page()) != null, token);
        var page = Page();
        if (!string.IsNullOrWhiteSpace(RequireNewComposer(page).Value.Current.Value))
            throw new InvalidOperationException("The Claude composer has a draft.");
        if (automatic && (preset == null || !Selected(page, preset.Name)))
        {
            token.ThrowIfCancellationRequested();
            var selector = Visible(page, ControlType.Button).Single(button =>
                new[] { "Ambiente: ", "Environment: ", "Pasta: ", "Folder: ", "Project: ", "Projeto: " }
                    .Any(prefix => button.Current.Name.StartsWith(prefix, StringComparison.Ordinal)) ||
                button.Current.Name is "Select folder" or "Selecionar pasta" or "Choose folder" or "Escolher pasta");
            ExpandEnvironmentMenu(selector);
            AutomationElement? Environments() => Visible(Page(), ControlType.MenuItem)
                .SingleOrDefault(item => item.Current.Name is "Ambientes" or "Environments");
            await WaitForClaudeAsync(() => Environments() != null, token);
            ExpandEnvironmentMenu(Environments()!);
            if (preset == null)
            {
                AutomationElement? Create() => Visible(Page(), ControlType.MenuItem).SingleOrDefault(item =>
                    item.Current.Name.StartsWith("Novo ambiente ", StringComparison.Ordinal) ||
                    item.Current.Name.StartsWith("New environment ", StringComparison.Ordinal));
                await WaitForClaudeAsync(() => Create() != null, token);
                if (ClaudeEnvironmentCatalog.Find(root, projects) != null)
                    throw new InvalidOperationException("The Claude catalog changed during setup.");
                token.ThrowIfCancellationRequested();
                ((InvokePattern)Create()!.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
                await WaitForClaudeAsync(() => Visible(Page(), ControlType.Window)
                    .Any(item => item.Current.Name is "New environment" or "Novo ambiente"), token);
                await CreateEnvironmentAsync(pid, handle, Path.GetFileName(root), root, projects, token);
                await WaitForClaudeAsync(() => (preset = ClaudeEnvironmentCatalog.Find(root, projects)) != null, token);
            }
            else
            {
                AutomationElement? Choice() => Visible(Page(), ControlType.RadioButton).SingleOrDefault(item =>
                    item.Current.Name.Split(',')[0].TrimEnd() == preset.Name);
                await WaitForClaudeAsync(() => Choice() != null, token);
                ClaudeEnvironmentCatalog.Verify(preset);
                token.ThrowIfCancellationRequested();
                ((InvokePattern)Choice()!.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
            }
            await WaitForClaudeAsync(() => Selected(Page(), preset!.Name), token);
        }
        var prepared = new ClaudeWorkspace(pid, handle, preset ??
            throw new InvalidOperationException("The workspace environment has not been saved."));
        VerifyEnvironment(prepared, root, projects);
        return prepared;
    }

    private static Composer SelectedComposer(ClaudeWorkspace prepared)
    {
        var page = BlankCodePage(CodeWindow(prepared.ProcessId, prepared.Handle));
        if (page == null || !Selected(page, prepared.Preset.Name))
            throw new InvalidOperationException("Select the saved environment on an empty local Claude Code page.");
        return RequireNewComposer(page);
    }

    internal static void VerifyEnvironment(ClaudeWorkspace prepared, string root, string[] projects)
    {
        ClaudeEnvironmentCatalog.Verify(prepared.Preset);
        if (!StringComparer.OrdinalIgnoreCase.Equals(root, prepared.Preset.Root) ||
            !projects.ToHashSet(StringComparer.OrdinalIgnoreCase).SetEquals(prepared.Preset.Projects) ||
            projects.Length != prepared.Preset.Projects.Length ||
            !string.IsNullOrWhiteSpace(SelectedComposer(prepared).Value.Current.Value))
            throw new InvalidOperationException("The workspace, Claude environment or draft changed before launch.");
    }
}
