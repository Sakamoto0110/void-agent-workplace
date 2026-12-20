using System.Diagnostics;
using System.Windows.Automation;

namespace Vaw.Setup;

internal sealed record ClaudeChat(int ProcessId, nint WindowHandle, string Conversation, string Title)
{
    public string Label => $"{Title}  ·  {Conversation[(Conversation.LastIndexOf('/') + 1)..]}";
}

internal static partial class ClaudeDesktop
{
    private static readonly Condition Documents = new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Document);
    private static readonly Condition Editors = new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit);
    private static readonly Condition Buttons = new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button);
    private static readonly string[] SendNames = ["Send", "Send message", "Send prompt", "Enviar", "Enviar mensagem", "Enviar prompt"];
    private static readonly string[] StopNames = ["Stop", "Stop response", "Stop Claude", "Parar", "Parar resposta", "Interromper"];

    internal static IReadOnlyList<ClaudeChat> Discover()
    {
        var result = new List<ClaudeChat>();
        foreach (Process process in Process.GetProcessesByName("Claude"))
        {
            using (process)
            {
                var processFilter = new PropertyCondition(AutomationElement.ProcessIdProperty, process.Id);
                foreach (AutomationElement window in AutomationElement.RootElement.FindAll(TreeScope.Children, processFilter))
                {
                    try
                    {
                        if (window.Current.IsOffscreen || window.Current.NativeWindowHandle == 0) continue;
                        foreach ((AutomationElement document, string conversation) in ReadDocuments(window))
                        {
                            if (FindEditor(document) is null) continue;
                            string label = string.IsNullOrWhiteSpace(document.Current.Name) ? window.Current.Name : document.Current.Name;
                            result.Add(new(process.Id, window.Current.NativeWindowHandle, conversation, label));
                        }
                    }
                    catch (ElementNotAvailableException)
                    {
                        // A Claude window can close during discovery.
                    }
                }
            }
        }
        return result.DistinctBy(chat => (chat.WindowHandle, chat.Conversation)).ToArray();
    }

    internal static void CheckReady(ClaudeChat target)
    {
        Composer current = Locate(target);
        if (!string.IsNullOrWhiteSpace(current.Value.Current.Value))
            throw new InvalidOperationException("The selected Claude chat has a draft. Its composer must be empty.");
        if (FindButton(current, StopNames) is not null)
            throw new InvalidOperationException("The selected Claude chat is still running a turn.");
    }

    internal static bool Send(ClaudeChat target, string prompt)
    {
        Composer original = Locate(target);
        if (!string.IsNullOrWhiteSpace(original.Value.Current.Value) || FindButton(original, StopNames) is not null)
            throw new InvalidOperationException("The selected Claude chat needs an empty, idle composer.");

        bool invoked = false;
        try
        {
            original.Value.SetValue(prompt);
            var timer = Stopwatch.StartNew();
            while (timer.Elapsed < TimeSpan.FromSeconds(3))
            {
                Composer current = Locate(target);
                string value = current.Value.Current.Value.Trim();
                if (value.Length != 0 && value != prompt)
                    throw new InvalidOperationException("The Claude draft changed before sending.");
                if (value == prompt && FindButton(current, SendNames) is { } send)
                {
                    invoked = true;
                    send.Invoke();
                    return true;
                }
                Thread.Sleep(80);
            }
            throw new InvalidOperationException("Claude did not expose an enabled Send button for the prepared message.");
        }
        catch (Exception error) when (invoked && error is InvalidOperationException or ElementNotAvailableException
            or System.Runtime.InteropServices.COMException)
        {
            // Invoke can return an error after the other process has already accepted the click.
            return false;
        }
        finally
        {
            if (!invoked)
            {
                try
                {
                    Composer current = Locate(target);
                    if (current.Value.Current.Value.Trim() == prompt) current.Value.SetValue("");
                }
                catch (Exception error) when (error is InvalidOperationException or ElementNotAvailableException
                    or System.Runtime.InteropServices.COMException)
                {
                    // The selected chat may have closed or changed while the draft was being prepared.
                }
            }
        }
    }

    private static Composer Locate(ClaudeChat target)
    {
        if (target.WindowHandle == 0) throw new InvalidOperationException("Select an open Claude Desktop chat.");
        var window = AutomationElement.FromHandle(target.WindowHandle);
        if (window.Current.ProcessId != target.ProcessId || window.Current.IsOffscreen)
            throw new InvalidOperationException("The selected Claude window has changed or is minimized.");
        using var process = Process.GetProcessById(target.ProcessId);
        if (!process.ProcessName.Equals("Claude", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("The selected window is no longer Claude Desktop.");
        var document = ReadDocuments(window).FirstOrDefault(row => row.Conversation == target.Conversation).Document;
        return document is not null && FindEditor(document) is { } composer
            ? composer : throw new InvalidOperationException("The selected Claude conversation is no longer open in this window.");
    }

    private static IEnumerable<(AutomationElement Document, string Conversation)> ReadDocuments(AutomationElement window)
    {
        foreach (AutomationElement document in window.FindAll(TreeScope.Descendants, Documents))
        {
            if (document.Current.IsOffscreen || !document.TryGetCurrentPattern(ValuePattern.Pattern, out object pattern)) continue;
            string address = ((ValuePattern)pattern).Current.Value;
            if (TryConversation(address) is { } conversation) yield return (document, conversation);
        }
    }

    internal static string? TryConversation(string address)
    {
        if (!Uri.TryCreate(address, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps ||
            !uri.IsDefaultPort || uri.Host != "claude.ai" || uri.UserInfo.Length != 0) return null;
        string[] path = uri.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
        if (path.Length != 2) return null;
        string identity = path[1];
        if (path[0] == "epitaxy" && identity.StartsWith("local_", StringComparison.Ordinal))
            identity = identity[6..];
        else if (path[0] != "chat")
            return null;
        return Guid.TryParseExact(identity, "D", out _) ? uri.GetLeftPart(UriPartial.Path).TrimEnd('/') : null;
    }

    private static Composer? FindEditor(AutomationElement document)
    {
        Composer? found = null;
        foreach (AutomationElement editor in document.FindAll(TreeScope.Descendants, Editors))
        {
            var attributes = editor.Current;
            if (attributes.IsOffscreen || !attributes.IsEnabled ||
                (attributes.Name is not ("Prompt" or "Message Claude" or "Mensagem para Claude") &&
                    !attributes.ClassName.Contains("ProseMirror", StringComparison.Ordinal))) continue;
            if (!editor.TryGetCurrentPattern(ValuePattern.Pattern, out object pattern) || ((ValuePattern)pattern).Current.IsReadOnly) continue;
            if (found is not null) return null;
            found = new(document, editor, (ValuePattern)pattern);
        }
        return found;
    }

    private static InvokePattern? FindButton(Composer composer, string[] names)
    {
        AutomationElement? anchor = composer.Editor;
        for (int level = 0; level < 9; level++)
        {
            anchor = TreeWalker.RawViewWalker.GetParent(anchor);
            if (anchor is null || anchor.Equals(composer.Document)) return null;
            var matches = anchor.FindAll(TreeScope.Descendants, Buttons).Cast<AutomationElement>()
                .Where(button => button.Current.IsEnabled && !button.Current.IsOffscreen &&
                    names.Contains(button.Current.Name, StringComparer.OrdinalIgnoreCase) &&
                    button.TryGetCurrentPattern(InvokePattern.Pattern, out _)).Take(2).ToArray();
            if (matches.Length > 0)
                return matches.Length == 1 ? (InvokePattern)matches[0].GetCurrentPattern(InvokePattern.Pattern) : null;
        }
        return null;
    }

    private sealed record Composer(AutomationElement Document, AutomationElement Editor, ValuePattern Value);
}
