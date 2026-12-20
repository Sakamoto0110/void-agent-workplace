using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Automation;

namespace Vaw.Setup;

internal static partial class ClaudeDesktop
{
    internal static async Task CreateEnvironmentAsync(int processId, nint windowHandle, string name,
        string root, string[] projects, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        string[] paths = [root, .. projects];
        if (string.IsNullOrWhiteSpace(name) || name != name.Trim() || name.Any(char.IsControl) ||
            paths.Length < 2 || paths.Any(path => !Path.IsPathFullyQualified(path) || path.Contains('"') ||
                path.Any(char.IsControl) || Path.GetFullPath(path) != path || !Directory.Exists(path) ||
                string.IsNullOrEmpty(Path.GetFileName(path))) ||
            paths.Select(Path.GetFileName).Distinct(StringComparer.OrdinalIgnoreCase).Count() != paths.Length)
            throw new InvalidOperationException("Claude needs an environment name and distinct, identifiable local folders.");

        var dialog = new NewEnvironmentDialog(processId, windowHandle, token);
        await dialog.SelectLocalAsync();
        string initial = Path.GetFileName(root);
        await dialog.AddAsync([root], "", [], initial, [initial]);
        string[] members = paths.Skip(1).Select(path => Path.GetFileName(path)).ToArray();
        string[] folders = [initial, .. members];
        await dialog.AddAsync(paths[1..], initial, [initial], initial, folders);
        await dialog.SaveAsync(initial, name, folders, members, paths);
    }

    // Anchor every operation to the original blank Code page and its original New environment
    // modal. A different page or a replacement modal must never inherit a pending action.
    private sealed class NewEnvironmentDialog(int processId, nint windowHandle, CancellationToken token)
    {
        private static readonly Condition Windows = OfType(ControlType.Window);
        private static readonly Condition Tabs = OfType(ControlType.TabItem);
        private static readonly Condition Combos = OfType(ControlType.ComboBox);
        private static readonly Condition Checks = OfType(ControlType.CheckBox);
        private AutomationElement? document;
        private AutomationElement? modal;

        private static Condition OfType(ControlType type) => new PropertyCondition(AutomationElement.ControlTypeProperty, type);

        private static IEnumerable<AutomationElement> Items(AutomationElement parent, Condition condition) =>
            parent.FindAll(TreeScope.Descendants, condition).Cast<AutomationElement>();

        private static AutomationElement? Find(AutomationElement parent, Condition condition, params string[] labels) =>
            Items(parent, condition).SingleOrDefault(item => labels.Contains(item.Current.Name, StringComparer.OrdinalIgnoreCase)
                && !item.Current.IsOffscreen);

        private static AutomationElement Require(AutomationElement parent, Condition condition, params string[] labels) =>
            Find(parent, condition, labels) ?? throw new InvalidOperationException($"Claude did not expose the {labels[0]} control.");

        private (AutomationElement Document, AutomationElement Modal) Locate(AutomationElement? pickerOwner = null)
        {
            token.ThrowIfCancellationRequested();
            using var process = Process.GetProcessById(processId);
            if (windowHandle == 0 || !process.ProcessName.Equals("Claude", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("The selected window is no longer Claude Desktop.");
            var window = pickerOwner ?? AutomationElement.FromHandle(windowHandle);
            if (window.Current.ProcessId != processId || window.Current.NativeWindowHandle != windowHandle ||
                window.Current.IsOffscreen || (pickerOwner == null && (!window.Current.IsEnabled ||
                    window.FindFirst(TreeScope.Children, new PropertyCondition(AutomationElement.ClassNameProperty, "#32770")) != null)))
                throw new InvalidOperationException("The Claude window changed or another dialog is open.");
            var page = Items(window, Documents).SingleOrDefault(item => !item.Current.IsOffscreen &&
                item.TryGetCurrentPattern(ValuePattern.Pattern, out var value) &&
                ((ValuePattern)value).Current.Value == "https://claude.ai/epitaxy");
            if (page == null || (document != null && !document.Equals(page)))
                throw new InvalidOperationException("Claude left the blank Code page.");
            var current = Require(page, Windows, "New environment", "Novo ambiente");
            if (modal != null && !modal.Equals(current))
                throw new InvalidOperationException("The Claude environment dialog changed.");
            document ??= page;
            modal ??= current;
            return (page, current);
        }

        private static SelectionItemPattern Local(AutomationElement form) =>
            (SelectionItemPattern)Require(form, Tabs, "Local").GetCurrentPattern(SelectionItemPattern.Pattern);

        private static ValuePattern Name(AutomationElement form) =>
            (ValuePattern)Require(form, Editors, "Name", "Nome").GetCurrentPattern(ValuePattern.Pattern);

        private static bool Matches(AutomationElement form, string expectedName, string[] folders)
        {
            if (!Local(form).Current.IsSelected || Name(form).Current.Value != expectedName) return false;
            var remove = Items(form, Buttons).Select(button => button.Current.Name)
                .Where(label => label.StartsWith("Remove ", StringComparison.Ordinal) ||
                    label.StartsWith("Remover ", StringComparison.Ordinal)).ToArray();
            return remove.Length == folders.Length &&
                folders.All(leaf => remove.Contains("Remove " + leaf) || remove.Contains("Remover " + leaf));
        }

        private (AutomationElement Document, AutomationElement Modal) Guard(string expectedName, string[] folders,
            AutomationElement? pickerOwner = null)
        {
            var target = Locate(pickerOwner);
            if (!Matches(target.Modal, expectedName, folders))
                throw new InvalidOperationException("The local environment name or folders changed. Check the draft in Claude.");
            token.ThrowIfCancellationRequested();
            return target;
        }

        private async Task WaitAsync(Func<bool> ready, string step)
        {
            var timer = Stopwatch.StartNew();
            var limit = TimeSpan.FromSeconds(10);
            while (timer.Elapsed < limit)
            {
                token.ThrowIfCancellationRequested();
                try
                {
                    // Only read-only probes can outlive their timeout. Never queue a late click.
                    var remaining = limit - timer.Elapsed;
                    if (remaining <= TimeSpan.Zero) break;
                    if (await Task.Run(ready, token).WaitAsync(remaining, token).ConfigureAwait(false)) return;
                }
                catch (Exception error) when (error is ElementNotAvailableException or COMException)
                {
                    // Chromium replaces elements while applying folder selections.
                }
                await Task.Delay(120, token).ConfigureAwait(false);
            }
            throw new TimeoutException($"Claude did not confirm {step}. Check the environment draft.");
        }

        internal async Task SelectLocalAsync()
        {
            var form = Locate().Modal;
            var tab = Local(form);
            if (!tab.Current.IsSelected)
            {
                if (Name(form).Current.Value.Length != 0 || Items(form, Buttons).Any(item =>
                    item.Current.Name.StartsWith("Remove ", StringComparison.Ordinal) ||
                    item.Current.Name.StartsWith("Remover ", StringComparison.Ordinal)))
                    throw new InvalidOperationException("The Claude environment dialog already contains a draft.");
                token.ThrowIfCancellationRequested();
                tab.Select();
            }
            await WaitAsync(() => Matches(Locate().Modal, "", []), "an empty local environment");
        }

        internal async Task AddAsync(string[] paths, string beforeName, string[] before, string afterName, string[] after)
        {
            bool first = before.Length == 0;
            string[] command = first ? ["Choose a folder", "Escolher uma pasta"] : ["Choose folders", "Escolher pastas"];
            string[] titles = first ? ["Select Folder", "Selecionar pasta"] : ["Choose folders", "Escolher pastas"];
            var form = Guard(beforeName, before).Modal;
            var combo = Require(form, Combos, "Add", "Adicionar");
            var menu = (ExpandCollapsePattern)combo.GetCurrentPattern(ExpandCollapsePattern.Pattern);
            if (!combo.Current.IsEnabled || menu.Current.ExpandCollapseState != ExpandCollapseState.Collapsed)
                throw new InvalidOperationException("The Claude Add menu is not ready.");
            token.ThrowIfCancellationRequested();
            menu.Expand();
            await WaitAsync(() => Find(Locate().Document, Buttons, command)?.Current.IsEnabled == true, command[0]);
            var button = Require(Guard(beforeName, before).Document, Buttons, command);
            if (!button.Current.IsEnabled) throw new InvalidOperationException("The Claude folder command is disabled.");
            token.ThrowIfCancellationRequested();
            ((InvokePattern)button.GetCurrentPattern(InvokePattern.Pattern)).Invoke();

            var owner = new PickerOwner(processId, windowHandle, titles,
                window => Matches(Locate(window).Modal, beforeName, before));
            await SelectFolderPathsAsync(owner, paths, () => Guard(beforeName, before, AutomationElement.FromHandle(windowHandle)), token);
            await WaitAsync(() => FolderMessages.Ready(windowHandle, processId) &&
                Matches(Locate().Modal, afterName, after), first ? "the workspace root" : "the project folders");
        }

        private static TogglePattern[]? ReadProjects(AutomationElement form, string[] members)
        {
            var worktrees = Items(form, Checks).Where(item =>
                item.Current.Name.StartsWith("Worktree ", StringComparison.Ordinal)).ToArray();
            var branches = Items(form, Buttons).Select(item => item.Current.Name)
                .Where(label => label.StartsWith("Branch ", StringComparison.Ordinal)).ToArray();
            if (branches.Length != members.Length || worktrees.Length != members.Length) return null;
            var toggles = new List<TogglePattern>();
            foreach (string leaf in members)
            {
                var check = worktrees.SingleOrDefault(item => item.Current.Name == $"Worktree for {leaf}" ||
                    item.Current.Name == $"Worktree para {leaf}");
                if (check == null || !branches.Any(label =>
                    (label.StartsWith($"Branch de {leaf}: ", StringComparison.Ordinal) && label.EndsWith(" Atual", StringComparison.Ordinal)) ||
                    (label.StartsWith($"Branch for {leaf}: ", StringComparison.Ordinal) && label.EndsWith(" Current", StringComparison.Ordinal))))
                    return null;
                toggles.Add((TogglePattern)check.GetCurrentPattern(TogglePattern.Pattern));
            }
            return toggles.ToArray();
        }

        internal async Task SaveAsync(string initial, string requested, string[] folders, string[] members, string[] paths)
        {
            TogglePattern[] Projects(string name) => ReadProjects(Guard(name, folders).Modal, members) ??
                throw new InvalidOperationException("Claude must use the current branch of each project.");

            await WaitAsync(() => ReadProjects(Guard(initial, folders).Modal, members) != null, "the current project branches");
            foreach (int index in Enumerable.Range(0, members.Length))
            {
                var worktree = Projects(initial)[index];
                if (worktree.Current.ToggleState == ToggleState.Off) continue;
                if (worktree.Current.ToggleState != ToggleState.On)
                    throw new InvalidOperationException("Claude did not report the project worktree setting.");
                token.ThrowIfCancellationRequested();
                worktree.Toggle();
                await WaitAsync(() => Projects(initial)[index].Current.ToggleState == ToggleState.Off, "worktree deactivation");
            }
            if (initial != requested)
            {
                var field = Name(Guard(initial, folders).Modal);
                token.ThrowIfCancellationRequested();
                field.SetValue(requested);
                await WaitAsync(() => Matches(Locate().Modal, requested, folders), "the requested environment name");
            }
            var form = Guard(requested, folders).Modal;
            var toggles = ReadProjects(form, members);
            var submit = Require(form, Buttons, "Create environment", "Criar ambiente");
            if (toggles == null || toggles.Any(toggle => toggle.Current.ToggleState != ToggleState.Off) ||
                !submit.Current.IsEnabled || !paths.All(Directory.Exists))
                throw new InvalidOperationException("Claude could not confirm all local folders, current branches and worktree settings.");
            token.ThrowIfCancellationRequested();
            ((InvokePattern)submit.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
        }
    }
}
