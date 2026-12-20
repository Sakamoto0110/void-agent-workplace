using System.IO;
using System.Windows;
using System.Windows.Controls;
using Vaw.Bridge;

namespace Vaw.Setup;

internal sealed class McpControlPanel : ScrollViewer
{
    private static readonly string[] BridgeTools = ["bridge_connect", "bridge_wait", "bridge_reply", "bridge_ask", "bridge_leave"];
    private readonly Window owner;
    private readonly string executable;
    private readonly string runtime;
    private readonly StackPanel controls = new() { Margin = new Thickness(0, 5, 5, 0) };
    private readonly TextBlock health = Note("Local handshake has not been checked.");
    private readonly TextBlock clientsObserved = Note("");
    private readonly TextBlock activity = Note("Select a pairing to see its latest activity.");
    private readonly TextBlock feedback = Note("");
    private readonly ClientRow[] clients;
    private bool started;
    private bool busy;

    internal McpControlPanel(Window owner, string executable, string runtime, Func<Task<bool>> saveExtension, Action? openDiagnostics = null)
    {
        this.owner = owner;
        this.executable = executable;
        this.runtime = runtime;
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        Content = controls;
        var server = Section("Local MCP server");
        server.Children.Add(Note($"Bridge {BridgeRelease.Version}  ·  Verify the installed server independently of open chats."));
        server.Children.Add(health);
        var probe = new Button { Content = "Verify MCP tools", HorizontalAlignment = HorizontalAlignment.Left };
        probe.Click += async (_, _) => await ProbeAsync();
        server.Children.Add(probe);

        var config = Section("User registrations");
        config.Children.Add(Note("Registration makes the tools available. Each client controls approval prompts and each chat must start listening."));
        config.Children.Add(clientsObserved);
        clients = [new("Codex", "codex", executable, runtime), new("Claude Code", "claude", executable, runtime)];
        foreach (var row in clients)
        {
            var description = new StackPanel { Margin = new Thickness(0, 4, 0, 4) };
            description.Children.Add(new TextBlock { Text = row.Name, FontWeight = FontWeights.SemiBold });
            description.Children.Add(row.Label);
            var actions = new WrapPanel();
            actions.Children.Add(row.Register);
            actions.Children.Add(row.Remove);
            row.Register.Click += async (_, _) => await ChangeAsync(row, register: true);
            row.Remove.Click += async (_, _) => await ChangeAsync(row, register: false);
            description.Children.Add(actions);
            config.Children.Add(description);
        }
        var reload = new Button { Content = "Refresh registrations", HorizontalAlignment = HorizontalAlignment.Left };
        reload.Click += async (_, _) => await RunAsync(RefreshRegistrationsAsync);
        config.Children.Add(reload);

        var desktop = Section("Claude Desktop");
        desktop.Children.Add(Note("Export a local bundle for this VAW installation. Install or update the .mcpb file in Claude Desktop separately."));
        var save = new Button { Content = "Save Claude Desktop extension…", HorizontalAlignment = HorizontalAlignment.Left };
        save.Click += async (_, _) => await RunAsync(async () =>
        {
            if (await saveExtension()) feedback.Text = "MCP bundle saved. Install it from Claude Desktop extensions.";
        });
        desktop.Children.Add(save);

        if (openDiagnostics is not null)
        {
            var traffic = Section("Pairing activity");
            traffic.Children.Add(activity);
            var details = new Button { Content = "Open traffic diagnostics", HorizontalAlignment = HorizontalAlignment.Left };
            details.Click += (_, _) => openDiagnostics();
            traffic.Children.Add(details);
        }
        controls.Children.Add(feedback);
        Loaded += async (_, _) =>
        {
            if (started) return;
            started = true;
            if (!File.Exists(executable)) health.Text = "The packaged bridge executable is missing.";
            await RunAsync(RefreshRegistrationsAsync);
        };
    }

    internal void UpdateActivity(Pairing? pair, IReadOnlyList<Exchange> history, int failures)
    {
        if (pair is null)
        {
            activity.Text = "Select a pairing to see its latest activity.";
            return;
        }

        int queued = history.Count(row => row.Read is null && row.Replied is null);
        int read = history.Count(row => row.Read is not null && row.Replied is null);
        int replied = history.Count(row => row.Replied is not null && row.Collected is null);
        int complete = history.Count(row => row.Collected is not null);
        string? inactive = BridgePresence.Inactive(pair);
        string Participant(string name, string? chat, bool listening, string? seen)
        {
            string state = inactive ?? BridgePresence.Role(chat != null, listening);
            string contact = seen == null ? "" : $"  ·  Last contact {Timestamp(seen)}";
            return $"{name}  ·  {state}{contact}\n";
        }
        activity.Text = Participant("Codex", pair.Codex, pair.CodexListening, pair.CodexSeen) +
            Participant("Claude", pair.Claude, pair.ClaudeListening, pair.ClaudeSeen) +
            $"{queued} queued  ·  {read} awaiting reply  ·  {replied} replies waiting for read  ·  {complete} complete  ·  {failures} recent errors";
    }

    private async Task ProbeAsync()
    {
        await RunAsync(async () =>
        {
            if (!File.Exists(executable))
            {
                health.Text = "The packaged bridge executable is missing.";
                return;
            }
            health.Text = "Checking both local MCP roles…";
            string[] results = await Task.WhenAll(CheckRoleAsync("codex", "Codex"), CheckRoleAsync("claude", "Claude"));
            health.Text = string.Join("\n", results) + $"\nChecked {DateTime.Now:g}";
        });
    }

    private async Task<string> CheckRoleAsync(string role, string label)
    {
        try
        {
            var result = await McpStdio.QueryAsync(executable, [role, runtime],
                new { protocolVersion = "2025-06-18", capabilities = new { }, clientInfo = new { name = "VAW Setup", version = "1.0.0" } },
                "notifications/initialized", "tools/list", new { });
            var tools = result.Items("tools").ToArray();
            var names = tools.Select(tool => tool.Str("name")).ToHashSet(StringComparer.Ordinal);
            bool verified = tools.Length == BridgeTools.Length && names.SetEquals(BridgeTools) &&
                tools.All(tool => tool["inputSchema"]?.Str("type") == "object" && tool["inputSchema"]?["properties"]?["chat"] != null);
            return verified ? $"{label} · handshake and five tools verified" : $"{label} · unexpected Bridge tool definitions";
        }
        catch (TimeoutException) { return $"{label} · local handshake timed out"; }
        catch (Exception error) when (error is IOException or InvalidOperationException or System.Text.Json.JsonException
            or System.ComponentModel.Win32Exception)
        {
            return $"{label} · local handshake failed";
        }
    }

    private async Task ChangeAsync(ClientRow row, bool register)
    {
        string change = register ? "Register" : "Remove";
        string? launcher = register ? executable : row.Control.RegisteredLauncher;
        string prompt = $"{change} the {McpClientControl.Name} entry for {row.Name}?\n\n{launcher}\n{runtime}\n\n" +
            (!register && row.Control.ToolPreferences != null ? "This also removes your saved Bridge tool approvals.\n" : "") +
            "This changes the user registration across projects. Reload the client to apply the change.";
        if (MessageBox.Show(owner, prompt, $"{change} MCP registration", MessageBoxButton.OKCancel,
                MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK) return;

        await RunAsync(async () =>
        {
            try
            {
                var operation = ActivityJournal.Start(runtime, $"{change} MCP · {row.Name}", launcher ?? runtime);
                try { await row.Control.ChangeAsync(register); }
                catch { ActivityJournal.Finish(operation, "Failed"); throw; }
                ActivityJournal.Finish(operation, "Completed");
                feedback.Text = $"{row.Name} registration updated. Reload the client to apply the change.";
            }
            finally { await RefreshRegistrationsAsync(); }
        });
    }

    private async Task RefreshRegistrationsAsync()
    {
        var statuses = await Task.WhenAll(clients.Select(row => row.Control.ReadAsync()));
        for (int index = 0; index < clients.Length; index++)
        {
            ClientRow row = clients[index];
            McpClientStatus status = statuses[index];
            row.Label.Text = status switch
            {
                McpClientStatus.Unavailable => "Client CLI unavailable",
                McpClientStatus.Unknown => "Registration could not be verified",
                McpClientStatus.Missing => "No user registration",
                McpClientStatus.Registered when !row.Control.CurrentLauncher =>
                    "Registered with an older or missing launcher. Review before replacing it.\n" + row.Control.RegisteredLauncher,
                McpClientStatus.Registered => "Registered for this runtime · " + row.Control.RegisteredLauncher +
                    (row.Control.ToolPreferences == null ? "" : "\nClient-specific tool approval preferences are saved."),
                McpClientStatus.Disabled => "Disabled in the client · " + row.Control.RegisteredLauncher,
                _ => "Registration is managed elsewhere or uses a different launcher"
            };
            row.Register.IsEnabled = status == McpClientStatus.Missing && File.Exists(executable);
            row.Remove.IsEnabled = status is McpClientStatus.Registered or McpClientStatus.Disabled;
        }
        clientsObserved.Text = $"Checked {DateTime.Now:g}";
    }

    private async Task RunAsync(Func<Task> action)
    {
        if (busy) return;
        busy = true;
        controls.IsEnabled = false;
        feedback.Text = "";
        try { await action(); }
        catch (TimeoutException) { feedback.Text = "The client did not respond in time."; }
        catch (InvalidOperationException error) { feedback.Text = error.Message; }
        catch (Exception error) when (error is IOException or System.Text.Json.JsonException or System.ComponentModel.Win32Exception or UnauthorizedAccessException)
        {
            feedback.Text = "The operation could not be completed. Refresh the registration status.";
        }
        finally
        {
            controls.IsEnabled = true;
            busy = false;
        }
    }

    private StackPanel Section(string title)
    {
        var content = new StackPanel();
        content.Children.Add(new TextBlock { Text = title, FontSize = 16, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 4) });
        controls.Children.Add(new Border { Style = (Style)owner.FindResource("Panel"), Child = content });
        return content;
    }

    private static TextBlock Note(string text) => new() { Text = text, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 5) };
    private static string Timestamp(string? time) => DateTimeOffset.TryParse(time, out var observed) ? observed.ToLocalTime().ToString("g") : "No contact recorded";

    private sealed class ClientRow(string name, string role, string executable, string runtime)
    {
        internal string Name { get; } = name;
        internal McpClientControl Control { get; } = new(role, executable, runtime);
        internal TextBlock Label { get; } = Note("Registration has not been checked.");
        internal Button Register { get; } = new() { Content = $"Register with {name}", IsEnabled = false };
        internal Button Remove { get; } = new() { Content = $"Remove {name} registration", IsEnabled = false };
    }
}
