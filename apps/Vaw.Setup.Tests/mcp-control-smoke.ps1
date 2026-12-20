[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SetupAssembly,
    [Parameter(Mandatory)][string]$BridgeExecutable
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$assembly = [Reflection.Assembly]::LoadFrom((Get-Item -LiteralPath $SetupAssembly).FullName)
$bridge = (Get-Item -LiteralPath $BridgeExecutable).FullName
$registration = $assembly.GetType('Vaw.Setup.McpClientControl', $true)
$stdio = $assembly.GetType('Vaw.Setup.McpStdio', $true)
$instance = [Reflection.BindingFlags]'Instance, NonPublic, Public'
$static = [Reflection.BindingFlags]'Static, NonPublic'
$observe = $registration.GetMethod('ReadAsync', $instance, [type[]]@())
$change = $registration.GetMethod('ChangeAsync', $instance)
$query = $stdio.GetMethod('QueryAsync', $static)
$fixture = [IO.Directory]::CreateTempSubdirectory('vaw-mcp-control-').FullName
$runtime = [IO.Directory]::CreateDirectory((Join-Path $fixture 'runtime')).FullName
[IO.File]::WriteAllText((Join-Path $runtime 'vaw.ps1'), '# Disposable runtime marker for the bridge handshake.')
$codexProfile = [IO.Directory]::CreateDirectory((Join-Path $fixture 'codex')).FullName
$claudeProfile = [IO.Directory]::CreateDirectory((Join-Path $fixture 'claude')).FullName
$previousCodexProfile = [Environment]::GetEnvironmentVariable('CODEX_HOME', 'Process')
$previousClaudeProfile = [Environment]::GetEnvironmentVariable('CLAUDE_CONFIG_DIR', 'Process')

function Confirm-State($Controller, [string]$Expected) {
    $state = $observe.Invoke($Controller, @()).GetAwaiter().GetResult()
    if ($state.ToString() -cne $Expected) { throw "Expected $Expected, observed $state." }
}

function Set-Registration($Controller, [bool]$Register) {
    $change.Invoke($Controller, @($Register)).GetAwaiter().GetResult() | Out-Null
}

try {
    [Environment]::SetEnvironmentVariable('CODEX_HOME', $codexProfile, 'Process')
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $claudeProfile, 'Process')
    foreach ($role in 'codex', 'claude') {
        $profile = if ($role -ceq 'codex') { Join-Path $codexProfile 'config.toml' } else { Join-Path $claudeProfile '.claude.json' }
        $controller = [Activator]::CreateInstance($registration, @($role, $bridge, $runtime))
        Confirm-State $controller 'Missing'
        Set-Registration $controller $true
        Confirm-State $controller 'Registered'
        $original = [IO.File]::ReadAllText($profile)
        if ($role -ceq 'codex') {
            $decision = $original + "`n[mcp_servers.vaw_bridge.tools.bridge_connect]`napproval_mode = `"approve`"`n"
            [IO.File]::WriteAllText($profile, $decision)
            $refused = $false
            try { Set-Registration $controller $false } catch { $refused = $true }
            if (!$refused) { throw 'Removed an entry after its saved tool preferences changed.' }
            Confirm-State $controller 'Registered'
            if ([IO.File]::ReadAllText($profile) -cne $decision) { throw 'Rewrote a saved approval.' }
            [IO.File]::WriteAllText($profile, $decision.Replace('tools.bridge_connect','tools.unrelated'))
            Confirm-State $controller 'OtherRegistration'
            $conflict = $original.Replace('"codex"', '"other-role"')
        } else {
            $config = $original | ConvertFrom-Json -AsHashtable
            $config.mcpServers.vaw_bridge.args[0] = 'other-role'
            $conflict = $config | ConvertTo-Json -Depth 16
        }
        [IO.File]::WriteAllText($profile, $conflict)
        Confirm-State $controller 'OtherRegistration'
        $refused = $false
        try { Set-Registration $controller $false } catch { $refused = $true }
        if (!$refused -or [IO.File]::ReadAllText($profile) -cne $conflict) { throw "Changed the unrelated $role registration." }

        # An earlier successful inspection cannot authorize removal after a
        # conflicting entry was observed, even if the original entry returns.
        [IO.File]::WriteAllText($profile, $original)
        $refused = $false
        try { Set-Registration $controller $false } catch { $refused = $true }
        if (!$refused -or [IO.File]::ReadAllText($profile) -cne $original) { throw 'Stale registration approval was reused.' }
        Confirm-State $controller 'Registered'
        if ($role -ceq 'codex') {
            $original = [regex]::Replace($original, '(?m)^\[mcp_servers\.vaw_bridge\]\r?\n', "[mcp_servers.vaw_bridge]`nenabled = false`n")
            [IO.File]::WriteAllText($profile, $original)
            $refused = $false
            try { Set-Registration $controller $false } catch { $refused = $true }
            if (!$refused -or [IO.File]::ReadAllText($profile) -cne $original) { throw 'Removed an entry after its enabled state changed.' }
            Confirm-State $controller 'Disabled'
        }
        Set-Registration $controller $false
        Confirm-State $controller 'Missing'
        Set-Registration $controller $true
        Confirm-State $controller 'Registered'
        Set-Registration $controller $false

        # An owner can manage a sibling portable build. A path swap between
        # inspection and confirmation must still refuse removal.
        foreach ($location in '.local/vaw-setup/windows-x64','tools/vaw/windows-x64') {
            $build = [IO.Directory]::CreateDirectory((Join-Path $runtime "$location/VAW-Setup-earlier")).FullName
            $folder = [IO.Directory]::CreateDirectory((Join-Path $build 'bridge')).FullName
            $earlier = [IO.Path]::Combine($folder, 'Vaw.Bridge.exe')
            foreach ($path in $earlier,(Join-Path $folder 'Vaw.Bridge.dll'),(Join-Path $build 'Vaw.Setup.exe')) {
                [IO.File]::WriteAllText($path, 'Fixture launcher marker. Never execute it.')
            }
            $legacy = [Activator]::CreateInstance($registration, @($role, $earlier, $runtime))
            Set-Registration $legacy $true
            $refused = $false
            try { Set-Registration $controller $false } catch { $refused = $true }
            if (!$refused) { throw 'An unreviewed change to a sibling build was accepted.' }
            Confirm-State $controller 'Registered'
            Set-Registration $controller $false
            Confirm-State $controller 'Missing'
        }

        $initial = [System.Text.Json.Nodes.JsonNode]::Parse('{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"VAW MCP control fixture","version":"1"}}')
        $arguments = [string[]]@($role, $runtime)
        $request = [object[]]@($bridge, $arguments, $initial.PSObject.BaseObject, 'notifications/initialized', 'tools/list', [System.Text.Json.Nodes.JsonObject]::new())
        $result = $query.Invoke($null, $request).GetAwaiter().GetResult()
        $tools = $result.ToJsonString() | ConvertFrom-Json -AsHashtable
        if (Compare-Object @('bridge_connect','bridge_wait','bridge_reply','bridge_ask','bridge_leave') @($tools.tools.name)) {
            throw "The $role server did not expose the expected tools."
        }
        "PASS: $role registration detection, same-name protection, removal, re-registration and MCP handshake."
    }
    if ((Test-Path -LiteralPath (Join-Path $runtime 'mcp/bridge.sqlite')) -or
        (Test-Path -LiteralPath (Join-Path $runtime '.local/setup-bridge/bridge.sqlite'))) { throw 'The handshake wrote bridge traffic.' }
} finally {
    [Environment]::SetEnvironmentVariable('CODEX_HOME', $previousCodexProfile, 'Process')
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $previousClaudeProfile, 'Process')
}
