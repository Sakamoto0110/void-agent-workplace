using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;

namespace Vaw.Setup;

internal static partial class ClaudeDesktop
{
    private sealed record PickerOwner(int ProcessId, nint WindowHandle, string[] Titles,
        Func<AutomationElement, bool> MatchesDocument);

    private static Task ChooseFoldersAsync(ClaudeChat target, string[] additionalPaths, Action checkAccess,
        CancellationToken token) =>
        SelectFolderPathsAsync(new PickerOwner(target.ProcessId, target.WindowHandle,
            ["Adicionar pastas a esta sessão", "Add folders to this session"],
            window => ReadDocuments(window).Any(row => row.Conversation == target.Conversation)),
            additionalPaths, checkAccess, token);

    private static async Task SelectFolderPathsAsync(PickerOwner target, string[] additionalPaths, Action checkAccess,
        CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        string[] paths = [.. additionalPaths];
        if (paths.Length == 0 || paths.Distinct(StringComparer.OrdinalIgnoreCase).Count() != paths.Length ||
            paths.Any(path => string.IsNullOrWhiteSpace(path) || path.Contains('"') || path.Any(char.IsControl) ||
                !Path.IsPathFullyQualified(path) || Path.GetFullPath(path) != path || !Directory.Exists(path)))
            throw new InvalidOperationException("Claude needs distinct, absolute paths to existing workspace folders.");

        string selection = paths.Length == 1 ? paths[0] : string.Join(" ", paths.Select(path => $"\"{path}\""));
        var timer = Stopwatch.StartNew();
        var limit = TimeSpan.FromSeconds(6);
        FolderPicker? picker = null;
        while (picker is null)
        {
            token.ThrowIfCancellationRequested();
            var remaining = limit - timer.Elapsed;
            if (remaining <= TimeSpan.Zero)
                throw new TimeoutException("Claude did not expose the expected folder dialog.");
            try
            {
                // Only discovery may be abandoned on timeout. Never schedule a late write or click.
                picker = await Task.Run(() => FindFolderPicker(target), token).WaitAsync(remaining, token).ConfigureAwait(false);
            }
            catch (Exception error) when (error is ElementNotAvailableException or COMException)
            {
                // The shell may be replacing controls while it populates the picker.
            }
            if (picker is null)
            {
                remaining = limit - timer.Elapsed;
                if (remaining > TimeSpan.Zero)
                    await Task.Delay(TimeSpan.FromMilliseconds(Math.Min(80, remaining.TotalMilliseconds)), token).ConfigureAwait(false);
            }
        }

        token.ThrowIfCancellationRequested();
        checkAccess();
        token.ThrowIfCancellationRequested();
        if (!picker.IsCurrent(target) || !FolderMessages.SetText(picker.Edit, selection))
            throw new InvalidOperationException("Could not set the folders in the selected Claude dialog.");

        // A user may switch chats or change the selection while the shell processes WM_SETTEXT.
        var current = await Task.Run(() => FindFolderPicker(target), token)
            .WaitAsync(limit, token).ConfigureAwait(false);
        if (current != picker || paths.Any(path => !Directory.Exists(path)) ||
            !picker.IsCurrent(target) || !FolderMessages.HasText(picker.Edit, selection))
            throw new InvalidOperationException("The Claude chat, folder picker or selection changed. Check the dialog manually.");
        token.ThrowIfCancellationRequested();
        checkAccess();
        token.ThrowIfCancellationRequested();
        if (!picker.IsCurrent(target) || !FolderMessages.HasText(picker.Edit, selection) || !FolderMessages.Click(picker.Confirm))
            throw new InvalidOperationException("Claude did not confirm the folder selection. Check the session before retrying.");
    }

    private static FolderPicker? FindFolderPicker(PickerOwner target)
    {
        var window = AutomationElement.FromHandle(target.WindowHandle);
        if (target.WindowHandle == 0 || window.Current.NativeWindowHandle != target.WindowHandle ||
            window.Current.ProcessId != target.ProcessId || window.Current.IsOffscreen)
            throw new InvalidOperationException("The selected Claude window has changed or is minimized.");
        var dialogs = window.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ClassNameProperty, "#32770"))
            .Cast<AutomationElement>().Where(item => !item.Current.IsOffscreen).ToArray();
        if (dialogs.Length == 0) return null;
        if (dialogs.Length != 1 || dialogs[0].Current.ProcessId != target.ProcessId ||
            !target.Titles.Contains(dialogs[0].Current.Name, StringComparer.OrdinalIgnoreCase))
            throw new InvalidOperationException("An unexpected dialog is open in Claude. No dialog was confirmed.");

        var dialog = dialogs[0];
        nint handle = dialog.Current.NativeWindowHandle;
        if (handle == 0 || !dialog.Current.IsEnabled) return null;
        nint FindControl(string className, string id)
        {
            // The shell also exposes panes and list entries with these IDs. Require the native class.
            var filter = new AndCondition(new PropertyCondition(AutomationElement.ClassNameProperty, className),
                new PropertyCondition(AutomationElement.AutomationIdProperty, id));
            var handles = dialog.FindAll(TreeScope.Descendants, filter).Cast<AutomationElement>()
                .Select(control => control.Current)
                .Where(control => control.ProcessId == target.ProcessId && control.IsEnabled && !control.IsOffscreen &&
                    control.NativeWindowHandle != 0 && FolderMessages.IsChild(handle, control.NativeWindowHandle))
                .Select(control => (nint)control.NativeWindowHandle).Distinct().ToArray();
            if (handles.Length > 1) throw new InvalidOperationException("The Claude folder dialog has ambiguous controls.");
            return handles.SingleOrDefault();
        }
        var picker = new FolderPicker(handle, FindControl("Edit", "1152"), FindControl("Button", "1"));
        if (picker.Edit == 0 || picker.Confirm == 0) return null;
        // The modal disables the composer, so validate the current document without locating the editor.
        if (!target.MatchesDocument(window) || !picker.IsCurrent(target))
            throw new InvalidOperationException("The folder picker no longer belongs to the selected Claude chat.");
        return picker;
    }

    private sealed record FolderPicker(nint Dialog, nint Edit, nint Confirm)
    {
        internal bool IsCurrent(PickerOwner target) =>
            FolderMessages.GetWindow(Dialog, 4 /* GW_OWNER */) == target.WindowHandle &&
            FolderMessages.IsChild(Dialog, Edit) && FolderMessages.IsChild(Dialog, Confirm) &&
            FolderMessages.Ready(Dialog, target.ProcessId) && FolderMessages.Ready(Edit, target.ProcessId) &&
            FolderMessages.Ready(Confirm, target.ProcessId);
    }

    private static class FolderMessages
    {
        private const uint Flags = 0x01 | 0x02; // SMTO_BLOCK | SMTO_ABORTIFHUNG
        private const uint TimeoutMs = 2000;
        private const uint WmSetText = 0x000C, WmGetText = 0x000D, BmClick = 0x00F5;

        internal static bool Ready(nint hwnd, int processId) =>
            GetWindowThreadProcessId(hwnd, out int owner) != 0 && owner == processId &&
            IsWindowVisible(hwnd) && IsWindowEnabled(hwnd);

        internal static bool SetText(nint edit, string value) =>
            SendMessageTimeoutW(edit, WmSetText, 0, value, Flags, TimeoutMs, out nuint result) != 0 && result != 0;

        internal static bool HasText(nint edit, string value)
        {
            var buffer = new StringBuilder(value.Length + 2);
            return SendMessageTimeoutW(edit, WmGetText, (nuint)buffer.Capacity, buffer, Flags, TimeoutMs, out nuint count) != 0 &&
                count == (nuint)value.Length && buffer.ToString() == value;
        }

        internal static bool Click(nint button) =>
            SendMessageTimeoutW(button, BmClick, 0, 0, Flags, TimeoutMs, out _) != 0;

        [DllImport("user32.dll")]
        internal static extern nint GetWindow(nint hwnd, uint command);
        [DllImport("user32.dll")]
        internal static extern bool IsChild(nint parent, nint child);
        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(nint hwnd, out int processId);
        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(nint hwnd);
        [DllImport("user32.dll")]
        private static extern bool IsWindowEnabled(nint hwnd);

        [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
        private static extern nint SendMessageTimeoutW(nint hwnd, uint message, nuint wParam, string text,
            uint flags, uint timeout, out nuint result);
        [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
        private static extern nint SendMessageTimeoutW(nint hwnd, uint message, nuint wParam, [Out] StringBuilder text,
            uint flags, uint timeout, out nuint result);
        [DllImport("user32.dll", ExactSpelling = true)]
        private static extern nint SendMessageTimeoutW(nint hwnd, uint message, nuint wParam, nint lParam,
            uint flags, uint timeout, out nuint result);
    }
}
