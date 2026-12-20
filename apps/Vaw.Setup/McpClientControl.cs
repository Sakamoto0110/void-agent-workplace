using System.IO;
using System.Text.Json.Nodes;

namespace Vaw.Setup;

internal enum McpClientStatus { Unavailable, Unknown, Missing, Registered, Disabled, OtherRegistration }

internal sealed class McpClientControl(string role, string bridge, string runtime)
{
    internal const string Name = "vaw_bridge";
    private readonly bool codex = role == "codex";
    internal string? RegisteredLauncher { get; private set; }
    internal string? ToolPreferences { get; private set; }
    internal bool CurrentLauncher => SamePath(RegisteredLauncher, bridge) && File.Exists(bridge);
    private McpClientStatus observed = McpClientStatus.Unknown;

    private void ResetObservation()
    {
        RegisteredLauncher = null;
        ToolPreferences = null;
        observed = McpClientStatus.Unknown;
    }

    internal async Task<McpClientStatus> ReadAsync()
    {
        ResetObservation();
        string? cli = FindCli();
        if (cli is null) return McpClientStatus.Unavailable;
        try { return await ReadAsync(cli); }
        catch (Exception error) when (error is IOException or System.Text.Json.JsonException or InvalidOperationException
            or System.ComponentModel.Win32Exception or TimeoutException or UnauthorizedAccessException)
        {
            return McpClientStatus.Unknown;
        }
    }

    internal async Task ChangeAsync(bool register)
    {
        string cli = FindCli() ?? throw new InvalidOperationException("The client CLI was not found.");
        string? reviewed = RegisteredLauncher;
        string? preferences = ToolPreferences;
        var reviewedState = observed;
        var before = await ReadAsync(cli);
        if (!register && (reviewed is null || before != reviewedState || !SamePath(RegisteredLauncher, reviewed) ||
            preferences != ToolPreferences))
            throw new InvalidOperationException("The registration changed. Refresh before removing it.");
        if (register && before != McpClientStatus.Missing || !register && before is not (McpClientStatus.Registered or McpClientStatus.Disabled))
            throw new InvalidOperationException("The registration changed or is managed elsewhere. Refresh its status.");
        if (register && !File.Exists(bridge)) throw new InvalidOperationException("The packaged VAW Bridge executable is missing.");

        string[] arguments = (codex, register) switch
        {
            (true, true) => ["mcp", "add", Name, "--", bridge, role, runtime],
            (true, false) => ["mcp", "remove", Name],
            (false, true) => ["mcp", "add", "--scope", "user", "--transport", "stdio", Name, "--", bridge, role, runtime],
            _ => ["mcp", "remove", "--scope", "user", Name]
        };
        var result = await VawClient.RunAsync(cli, arguments, Path.GetTempPath(), timeout: TimeSpan.FromSeconds(12));
        if (result.ExitCode != 0) throw new InvalidOperationException("The client CLI refused the registration change.");
        McpClientStatus after = await ReadAsync(cli);
        if (register ? after != McpClientStatus.Registered : after is McpClientStatus.Registered or McpClientStatus.Disabled or McpClientStatus.Unknown)
            throw new InvalidOperationException("The client did not confirm the registration change.");
    }

    private async Task<McpClientStatus> ReadAsync(string cli)
    {
        ResetObservation();
        observed = codex ? await ReadCodexAsync(cli) : await ReadClaudeAsync();
        if (observed is not (McpClientStatus.Registered or McpClientStatus.Disabled))
            RegisteredLauncher = null;
        return observed;
    }

    internal async Task<McpClientStatus> ReadCodexAsync(string cli, string? cwd = null)
    {
        var result = await McpStdio.QueryAsync(cli, ["app-server", "--listen", "stdio://"],
            new { clientInfo = new { name = "vaw_setup", version = "1.0.0" } }, "initialized", "config/read", new { includeLayers = true, cwd });
        return InspectCodex(result);
    }

    private async Task<McpClientStatus> ReadClaudeAsync()
    {
        string? alternate = Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR");
        string path = alternate is { Length: > 0 } ? Path.Combine(alternate, ".claude.json")
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude.json");
        if (!Path.IsPathFullyQualified(path)) return McpClientStatus.Unknown;
        try { return InspectClaude(JsonNode.Parse(await File.ReadAllTextAsync(path))); }
        catch (FileNotFoundException) { return McpClientStatus.Missing; }
        catch (DirectoryNotFoundException) { return McpClientStatus.Missing; }
    }

    internal McpClientStatus InspectCodex(JsonObject response)
    {
        ResetObservation();
        if (response["config"] is not JsonObject effective || response["layers"] is not JsonArray layers)
            return McpClientStatus.Unknown;
        JsonObject? user = null;
        foreach (JsonNode? layer in layers)
        {
            if (layer?["config"] is not JsonObject config || layer["name"] is not JsonObject source)
                return McpClientStatus.Unknown;
            if (config["mcp_servers"] is not JsonObject servers || !servers.ContainsKey(Name)) continue;
            if (source.Str("type") != "user" || source["profile"] is not null || user is not null || servers[Name] is not JsonObject entry)
                return McpClientStatus.OtherRegistration;
            user = entry;
        }
        if (effective["mcp_servers"] is not (null or JsonObject)) return McpClientStatus.Unknown;
        JsonNode? active = effective["mcp_servers"]?[Name];
        if (user is null) return active is null ? McpClientStatus.Missing : McpClientStatus.OtherRegistration;
        if (!Matches(user) || active is not JsonObject current || !SamePath(current.Str("command"), user.Str("command")) ||
            !Matches(current, effective: true) || !JsonNode.DeepEquals(user["tools"], current["tools"]))
            return McpClientStatus.OtherRegistration;
        ToolPreferences = user["tools"]?.ToJsonString();
        return user["enabled"]?.GetValue<bool>() == false || current["enabled"]?.GetValue<bool>() == false
            ? McpClientStatus.Disabled : McpClientStatus.Registered;
    }

    internal McpClientStatus InspectClaude(JsonNode? settings)
    {
        ResetObservation();
        if (settings is not JsonObject document) return McpClientStatus.Unknown;
        if (!document.ContainsKey("mcpServers")) return McpClientStatus.Missing;
        if (document["mcpServers"] is not JsonObject servers) return McpClientStatus.Unknown;
        return !servers.ContainsKey(Name) ? McpClientStatus.Missing : servers[Name] is JsonObject entry && Matches(entry)
            ? McpClientStatus.Registered : McpClientStatus.OtherRegistration;
    }

    // Codex records a user's decision for a particular tool on the server
    // registration. Recognize these settings without applying or rewriting them.
    private static bool BridgeToolPreferences(JsonNode? value) => value is JsonObject tools && tools.All(tool =>
        tool.Key is "bridge_connect" or "bridge_wait" or "bridge_ask" or "bridge_reply" or "bridge_leave" &&
        tool.Value is JsonObject { Count: 1 } policy && policy["approval_mode"] is JsonValue mode &&
        mode.TryGetValue<string>(out var setting) && setting is "approve" or "prompt" or "auto");

    private bool Matches(JsonObject entry, bool effective = false)
    {
        bool HasUnsupportedField(string field) => field switch
        {
            "type" or "command" or "args" or "env" or "enabled" => false,
            "tools" when codex => !BridgeToolPreferences(entry[field]),
            "environment_id" when effective => entry.Str(field) != "local",
            "startup_timeout_sec" or "tool_timeout_sec" when effective => entry[field] is not null,
            _ => true
        };
        if (entry.Any(field => HasUnsupportedField(field.Key)) ||
            entry["type"] is not null && entry.Str("type") != "stdio" ||
            entry["env"] is not (null or JsonObject { Count: 0 }) ||
            entry["enabled"] is not null && (!codex || entry["enabled"] is not JsonValue enabled || !enabled.TryGetValue<bool>(out _)) ||
            entry["args"] is not JsonArray { Count: 2 } args || args[0] is not JsonValue name ||
            !name.TryGetValue<string>(out string? registeredRole) || registeredRole != role || args[1] is not JsonValue root ||
            !root.TryGetValue<string>(out string? registeredRoot)) return false;

        string launcher = entry.Str("command");
        if (!SamePath(registeredRoot, runtime) || !(SamePath(launcher, bridge) || IsSiblingBuild(launcher))) return false;
        RegisteredLauncher = launcher;
        return true;
    }

    // An earlier portable build can own this exact runtime and role. Never
    // execute the old launcher. Its full path is reviewed again before removal.
    private bool IsSiblingBuild(string launcher)
    {
        if (!Path.IsPathFullyQualified(launcher)) return false;
        var file = new FileInfo(launcher);
        var folder = file.Directory;
        var build = folder?.Parent;
        if (!file.Exists || file.Name != "Vaw.Bridge.exe" || folder?.Name != "bridge" ||
            build?.Parent is not { } parent || !build.Name.StartsWith("VAW-Setup-", StringComparison.OrdinalIgnoreCase) ||
            !(SamePath(parent.FullName, Path.Combine(runtime, ".local", "vaw-setup", "windows-x64")) ||
              SamePath(parent.FullName, Path.Combine(runtime, "tools", "vaw", "windows-x64")))) return false;
        var app = new FileInfo(Path.Combine(build.FullName, "Vaw.Setup.exe"));
        var server = new FileInfo(Path.Combine(folder.FullName, "Vaw.Bridge.dll"));
        FileSystemInfo[] members = [parent, build, folder, file, app];
        if (!members.All(item => item.Exists && !item.Attributes.HasFlag(FileAttributes.ReparsePoint))) return false;
        if (server.Exists) return !server.Attributes.HasFlag(FileAttributes.ReparsePoint);
        // A single-file sibling has no managed DLL next to its app host.
        // Verify the identities and matching build stamp without executing it.
        var bridgeInfo = System.Diagnostics.FileVersionInfo.GetVersionInfo(file.FullName);
        var setupInfo = System.Diagnostics.FileVersionInfo.GetVersionInfo(app.FullName);
        return bridgeInfo.ProductName == "Vaw.Bridge" && setupInfo.ProductName == "Vaw.Setup" &&
            !string.IsNullOrEmpty(bridgeInfo.ProductVersion) && bridgeInfo.ProductVersion == setupInfo.ProductVersion;
    }

    private static bool SamePath(string? path, string expected)
    {
        if (string.IsNullOrEmpty(path) || !Path.IsPathFullyQualified(path)) return false;
        try
        {
            return string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(path)),
                Path.TrimEndingDirectorySeparator(Path.GetFullPath(expected)), StringComparison.OrdinalIgnoreCase);
        }
        catch (ArgumentException) { return false; }
    }

    internal string? FindCli()
    {
        string additional = codex ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "OpenAI", "Codex", "bin")
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin");
        return VawClient.ExecutableCandidates(role + ".exe", additional).FirstOrDefault(File.Exists);
    }
}
