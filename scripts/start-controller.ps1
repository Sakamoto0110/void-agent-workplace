#requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PolicyPath,
    [Parameter(Mandatory)][string]$EvidenceDirectory
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src/VoidAgent.Controller/VoidAgent.Controller.psm1') -WarningAction SilentlyContinue
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false, $true)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$sessionId = $null
try {
    $sessionId = New-VoidAgentController -PolicyPath $PolicyPath -EvidenceDirectory $EvidenceDirectory -TransportPath $PSCommandPath
    $initialized = $false
    $initializationSent = $false
    while ($null -ne ($line = [Console]::ReadLine())) {
        if ($line.Length -gt 262144) { throw 'MCP input exceeds the request size limit.' }
        $reply = @{jsonrpc = '2.0'; id = $null}
        try {
            $parsedRequest = ConvertFrom-VoidAgentControllerJson -Json $line
            $request = $parsedRequest.Value
        }
        catch {
            $reply.error = @{code = -32700; message = 'Invalid JSON or unsupported value representation.'}
            [Console]::WriteLine(($reply | ConvertTo-Json -Compress -Depth 100 -WarningAction Stop))
            continue
        }
        if ($parsedRequest.Kind -cne 'Object' -or $request -isnot [Collections.IDictionary] -or -not $request.Contains('jsonrpc') -or
            -not $request.Contains('method') -or $request.jsonrpc -cne '2.0' -or $request.method -isnot [string] -or
            ($request.Contains('id') -and ($null -eq $request.id -or $request.id -is [bool] -or
                ($request.id -isnot [string] -and $request.id -isnot [long] -and $request.id -isnot [int])))) {
            $reply.error = @{code = -32600; message = 'Invalid JSON-RPC request.'}
        }
        elseif (-not $request.Contains('id')) {
            if ($request.method -ceq 'notifications/initialized' -and $initializationSent) { $initialized = $true }
            continue
        }
        else {
            $reply.id = $request.id
            switch -CaseSensitive ($request.method) {
                'initialize' {
                    if ($initializationSent) { $reply.error = @{code = -32600; message = 'Already initialized.'}; break }
                    if (-not $request.Contains('params') -or $request.params -isnot [Collections.IDictionary] -or
                        -not $request.params.Contains('protocolVersion') -or $request.params.protocolVersion -isnot [string] -or
                        -not $request.params.Contains('capabilities') -or $request.params.capabilities -isnot [Collections.IDictionary] -or
                        -not $request.params.Contains('clientInfo') -or $request.params.clientInfo -isnot [Collections.IDictionary] -or
                        -not $request.params.clientInfo.Contains('name') -or $request.params.clientInfo.name -isnot [string] -or
                        -not $request.params.clientInfo.Contains('version') -or $request.params.clientInfo.version -isnot [string]) {
                        $reply.error = @{code = -32602; message = 'Expected protocolVersion, capabilities, and clientInfo.'}; break
                    }
                    $reply.result = @{
                        protocolVersion = '2025-06-18'; capabilities = @{tools = @{}}
                        serverInfo = @{name = 'void-agent-controller'; version = (Get-Content -Raw -LiteralPath (Join-Path $infrastructureRoot 'version.json') | ConvertFrom-Json).version}
                        instructions = 'Use controller_status for available actions. Follow recoverable prerequisite guidance in this session. Terminal results prohibit further effects. Completion never grants independent acceptance.'
                    }
                    $initializationSent = $true
                }
                'ping' { $reply.result = @{} }
                'tools/list' {
                    if (-not $initialized) { $reply.error = @{code = -32002; message = 'Initialize first.'}; break }
                    $reply.result = @{tools = @(Get-VoidAgentControllerTools -SessionId $sessionId)}
                }
                'tools/call' {
                    if (-not $initialized) { $reply.error = @{code = -32002; message = 'Initialize first.'}; break }
                    if (-not $request.Contains('params') -or $request.params -isnot [Collections.IDictionary] -or
                        -not $request.params.Contains('name') -or $request.params.name -isnot [string] -or
                        [string]::IsNullOrEmpty($request.params.name)) {
                        $reply.error = @{code = -32602; message = 'Expected a tool name.'}; break
                    }
                    $arguments = @{}
                    if ($request.params.Contains('arguments')) { $arguments = $request.params.arguments }
                    $result = Invoke-VoidAgentController -SessionId $sessionId -Operation $request.params.name -Arguments $arguments
                    if ($result.code -ceq 'unknown_operation') {
                        $reply.error = @{code = -32602; message = 'Unknown tool.'; data = $result}
                    }
                    else {
                        $reply.result = @{
                            content = @(@{type = 'text'; text = ($result | ConvertTo-Json -Depth 100 -Compress -WarningAction Stop)})
                            structuredContent = $result; isError = ($result.disposition -cne 'success')
                        }
                    }
                }
                default { $reply.error = @{code = -32601; message = 'Method not found.'} }
            }
        }
        [Console]::WriteLine(($reply | ConvertTo-Json -Compress -Depth 100 -WarningAction Stop))
    }
}
catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
finally {
    if ($null -ne $sessionId) { Close-VoidAgentController -SessionId $sessionId }
}
