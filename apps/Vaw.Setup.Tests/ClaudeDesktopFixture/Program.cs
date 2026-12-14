using System.IO;
using System.Threading;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using Vaw.Setup;

internal static class Program
{
    private const string EmptySession = "https://claude.ai/epitaxy/local_4f1e8552-4d92-48da-b43b-96afc1ef951e";
    private const string DraftSession = "https://claude.ai/chat/80a29f32-20e1-49d6-8651-84ccd6035be4";
    private const string Message = "VAW Setup fixture invitation";

    [STAThread]
    private static int Main(string[] args)
    {
        if (args is ["host", var path])
        {
            var app = new Application();
            Window empty = CreateWindow(EmptySession, "", path);
            empty.ContentRendered += (_, _) => File.WriteAllText(path + ".ready", EmptySession);
            CreateWindow(DraftSession, "Preserved draft", path + ".draft").Show();
            return app.Run(empty);
        }
        if (args is not ["verify", var pid, var receipt]) throw new ArgumentException("Provide a fixture process and receipt.");
        int processId = int.Parse(pid);
        ClaudeChat[] visible = [];
        var end = DateTime.UtcNow.AddSeconds(15);
        while (DateTime.UtcNow < end && visible.Length < 2)
        {
            visible = ClaudeDesktop.Discover().Where(chat => chat.ProcessId == processId).ToArray();
            if (visible.Length < 2) Thread.Sleep(160);
        }
        ClaudeChat emptyChat = visible.Single(chat => chat.Conversation == EmptySession);
        ClaudeChat draftChat = visible.Single(chat => chat.Conversation == DraftSession);
        Refuses(() => ClaudeDesktop.Send(draftChat, Message));
        Refuses(() => ClaudeDesktop.Send(emptyChat with { Conversation = DraftSession }, Message));
        if (File.Exists(receipt) || File.Exists(receipt + ".draft"))
            throw new InvalidOperationException("The sender invoked the wrong conversation.");
        if (!ClaudeDesktop.Send(emptyChat, Message)) throw new InvalidOperationException("The fixture send was uncertain.");
        end = DateTime.UtcNow.AddSeconds(5);
        while (!File.Exists(receipt) && DateTime.UtcNow < end) Thread.Sleep(80);
        if (File.ReadAllText(receipt) != Message || File.Exists(receipt + ".draft"))
            throw new InvalidOperationException("The cursor dispatched an unexpected message or destination.");
        Console.WriteLine("PASS: Claude desktop dispatch, redirected conversation guard and draft protection");
        return 0;
    }

    private static void Refuses(Action attempt)
    {
        try { attempt(); }
        catch (InvalidOperationException) { return; }
        throw new InvalidOperationException("The dispatch should have been rejected.");
    }

    private static Window CreateWindow(string conversation, string draft, string response)
    {
        var editor = new TextBox { Text = draft, Margin = new Thickness(8) };
        AutomationProperties.SetName(editor, "Prompt");
        var send = new Button { Content = "Enviar", Margin = new Thickness(8) };
        send.Click += (_, _) =>
        {
            File.WriteAllText(response, editor.Text);
            editor.Clear();
        };
        var form = new StackPanel();
        form.Children.Add(editor);
        form.Children.Add(send);
        var document = new ChatDocument(conversation);
        document.Children.Add(new GroupBox { Header = "Composer", Content = form });
        return new Window
        {
            Title = draft.Length == 0 ? "VAW synthetic empty Claude chat" : "VAW synthetic draft Claude chat",
            Content = document, Width = 360, Height = 180
        };
    }

    private sealed class ChatDocument(string conversation) : StackPanel
    {
        protected override AutomationPeer OnCreateAutomationPeer() => new ChatDocumentPeer(this, conversation);
    }

    private sealed class ChatDocumentPeer(ChatDocument owner, string conversation) : FrameworkElementAutomationPeer(owner), IValueProvider
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Document;
        protected override string GetNameCore() => "Synthetic session";
        public override object? GetPattern(PatternInterface patternInterface) =>
            patternInterface == PatternInterface.Value ? this : base.GetPattern(patternInterface);
        string IValueProvider.Value => conversation;
        bool IValueProvider.IsReadOnly => true;
        void IValueProvider.SetValue(string value) => throw new InvalidOperationException("A session address is read-only.");
    }
}
