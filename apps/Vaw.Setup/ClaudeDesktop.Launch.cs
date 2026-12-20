using System.Windows.Automation;
using Vaw.Bridge;

namespace Vaw.Setup;

internal static partial class ClaudeDesktop
{
    internal static async Task<NativeClaudeSession> StartInEnvironmentAsync(ClaudeWorkspace prepared,
        string prompt, Func<bool> joined, CancellationToken token)
    {
        var preset = prepared.Preset;
        token.ThrowIfCancellationRequested();
        var existing = ClaudeSessionFolders.ExistingDesktopIds();
        VerifyEnvironment(prepared, preset.Root, preset.Projects);
        var original = SelectedComposer(prepared);
        bool submitted = false;
        static string Normalize(string value) => value.Trim().ReplaceLineEndings("\n");
        try
        {
            token.ThrowIfCancellationRequested();
            if (!string.IsNullOrWhiteSpace(original.Value.Current.Value)) throw new InvalidOperationException();
            original.Value.SetValue(prompt);
            await WaitForClaudeAsync(() =>
            {
                var current = SelectedComposer(prepared);
                if (!current.Editor.Equals(original.Editor)) throw new InvalidOperationException();
                if (Normalize(current.Value.Current.Value) != Normalize(prompt)) return false;
                if (FindButton(current, SendNames) is not { } send) return false;
                ClaudeEnvironmentCatalog.Verify(preset);
                token.ThrowIfCancellationRequested();
                if (Normalize(current.Value.Current.Value) != Normalize(prompt)) throw new InvalidOperationException();
                // Invoke may succeed even if the old control disappears during the call.
                submitted = true;
                try { send.Invoke(); }
                catch (Exception e) when (e is ElementNotAvailableException or InvalidOperationException
                    or System.Runtime.InteropServices.COMException) { }
                return true;
            }, token);
        }
        finally
        {
            if (!submitted)
            {
                try
                {
                    var current = SelectedComposer(prepared);
                    if (current.Editor.Equals(original.Editor) && Normalize(current.Value.Current.Value) == Normalize(prompt))
                        current.Value.SetValue("");
                }
                catch (Exception e) when (e is InvalidOperationException or ElementNotAvailableException
                    or System.Runtime.InteropServices.COMException or ArgumentException) { }
            }
        }

        Guid desktop = Guid.Empty;
        const string prefix = "https://claude.ai/epitaxy/local_";
        await WaitForClaudeAsync(() =>
        {
            var window = CodeWindow(prepared.ProcessId, prepared.Handle);
            var page = ReadDocuments(window).SingleOrDefault().Conversation;
            if (page == null) return false;
            if (!page.StartsWith(prefix, StringComparison.Ordinal) ||
                !Guid.TryParseExact(page[prefix.Length..], "D", out desktop) ||
                desktop == Guid.Empty || existing.Contains(desktop))
                throw new InvalidOperationException("Claude did not open a new local session.");
            return true;
        }, token);

        // Session metadata may appear before the MCP tool is even requested.
        // The new Desktop identity, its actual folder grants and the join must all agree.
        while (!joined()) await Task.Delay(600, token);
        Guid? cli = null;
        await WaitForClaudeAsync(() =>
            (cli = ClaudeSessionFolders.VerifyNative(desktop, preset.Root, preset.Projects, preset.Id)).HasValue, token);
        ClaudeEnvironmentCatalog.Verify(preset);
        return new(desktop, cli!.Value, preset.Id);
    }

    // Renaming is cosmetic. Never submit another model turn, select a sidebar
    // item by title, or revoke a working pair if the title control is missing.
    internal static async Task<bool> NameNewSessionAsync(ClaudeWorkspace workspace, Guid desktop,
        string title, CancellationToken token)
    {
        try
        {
            AutomationElement Page() =>
                ReadDocuments(CodeWindow(workspace.ProcessId, workspace.Handle)).Single(row =>
                    row.Conversation == $"https://claude.ai/epitaxy/local_{desktop:D}").Document;
            AutomationElement? TitleButton() => Visible(Page(), ControlType.ToolBar)
                .SelectMany(bar => Visible(bar, ControlType.Button)).SingleOrDefault(button =>
                    button.Current.Name.EndsWith(", rename session", StringComparison.OrdinalIgnoreCase) ||
                    button.Current.Name.EndsWith(", renomear sessão", StringComparison.OrdinalIgnoreCase));
            bool Named() => TitleButton()?.Current.Name.StartsWith(title + ", ", StringComparison.Ordinal) == true;
            AutomationElement? NameField() => Visible(Page(), ControlType.ToolBar)
                .SelectMany(bar => Visible(bar, ControlType.Edit)).SingleOrDefault(field =>
                    field.Current.Name is "Session name" or "Nome da sessão");
            await WaitForClaudeAsync(() => TitleButton() != null && FindEditor(Page()) is { } composer &&
                FindButton(composer, StopNames) == null, token);
            if (Named()) return true;
            var button = TitleButton()!;
            string original = button.Current.Name;
            token.ThrowIfCancellationRequested();
            ((InvokePattern)button.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
            await WaitForClaudeAsync(() => NameField() != null, token);
            var name = (ValuePattern)NameField()!.GetCurrentPattern(ValuePattern.Pattern);
            if (name.Current.IsReadOnly || !original.StartsWith(name.Current.Value + ", ", StringComparison.Ordinal))
                return false;
            token.ThrowIfCancellationRequested();
            name.SetValue(title);
            await WaitForClaudeAsync(() => name.Current.Value == title, token);
            // Claude commits the inline edit when the field loses focus.
            FindEditor(Page())?.Editor.SetFocus();
            await WaitForClaudeAsync(Named, token);
            return true;
        }
        catch (Exception) when (!token.IsCancellationRequested) { return false; }
    }
}
