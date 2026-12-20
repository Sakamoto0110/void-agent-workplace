using System.Diagnostics;
using System.Windows.Automation;

namespace Vaw.Setup;

internal static partial class ClaudeDesktop
{
    internal static ClaudeChat? FindSession(Guid session) => Discover().SingleOrDefault(chat =>
        chat.Conversation == $"https://claude.ai/epitaxy/local_{session:D}");

    // --desktop --resume does not carry --add-dir into the desktop session.
    // Only use the session-scoped picker. Never edit a client's private files.
    internal static async Task EnsureFoldersAsync(Guid session, string root, string[] roots,
        Action checkAccess, CancellationToken token)
    {
        var expected = new HashSet<string>(roots, StringComparer.OrdinalIgnoreCase);
        if (!expected.Contains(root) || session == Guid.Empty || expected.Count != roots.Length)
            throw new InvalidOperationException("Invalid Claude folder selection.");
        var timer = Stopwatch.StartNew();
        bool submitted = false;
        while (timer.Elapsed < TimeSpan.FromSeconds(20))
        {
            token.ThrowIfCancellationRequested();
            var current = ClaudeSessionFolders.Read(session, root);
            if (current != null)
            {
                if (!expected.IsSupersetOf(current))
                    throw new InvalidOperationException("Claude has folders outside this pairing. Review the session.");
                if (expected.SetEquals(current))
                {
                    checkAccess();
                    return;
                }
                if (!submitted && FindSession(session) is { } chat)
                {
                    string[] missing = expected.Except(current, StringComparer.OrdinalIgnoreCase).ToArray();
                    CheckReady(chat);
                    checkAccess();
                    await OpenFolderMenuAsync(chat, token);
                    await ChooseFoldersAsync(chat, missing, checkAccess, token);
                    submitted = true;
                }
            }
            await Task.Delay(250, token);
        }
        throw new TimeoutException("Check the Claude session folders and any open prompts.");
    }

    private static async Task OpenFolderMenuAsync(ClaudeChat chat, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        var window = AutomationElement.FromHandle(chat.WindowHandle);
        if (window.FindFirst(TreeScope.Children, new PropertyCondition(AutomationElement.ClassNameProperty, "#32770")) != null)
            throw new InvalidOperationException("Finish the open Claude dialog before adding folders.");
        var composer = Locate(chat);
        AutomationElement? anchor = composer.Editor;
        for (int depth = 0; depth < 9; depth++)
        {
            anchor = TreeWalker.RawViewWalker.GetParent(anchor);
            if (anchor == null || anchor.Equals(composer.Document)) break;
            var button = anchor.FindAll(TreeScope.Descendants, Buttons).Cast<AutomationElement>()
                .SingleOrDefault(item => !item.Current.IsOffscreen && item.Current.IsEnabled &&
                    item.Current.Name is "Add" or "Adicionar");
            if (button == null) continue;
            var menu = (ExpandCollapsePattern)button.GetCurrentPattern(ExpandCollapsePattern.Pattern);
            if (menu.Current.ExpandCollapseState != ExpandCollapseState.Collapsed) break;
            menu.Expand();
            var filter = new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem);
            for (int attempt = 0; attempt < 15; attempt++)
            {
                await Task.Delay(120, token);
                var command = composer.Document.FindAll(TreeScope.Descendants, filter).Cast<AutomationElement>()
                    .SingleOrDefault(item => item.Current.IsEnabled && !item.Current.IsOffscreen &&
                        item.Current.Name is "Add folder" or "Adicionar pasta");
                if (command == null) continue;
                CheckReady(chat);
                token.ThrowIfCancellationRequested();
                ((InvokePattern)command.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
                return;
            }
            break;
        }
        throw new InvalidOperationException("The Claude Add folder menu is unavailable.");
    }
}
