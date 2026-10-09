# Local synthetic MCP clients only. These are author checks, not native-agent qualification.
[CmdletBinding()]
param([string]$ControllerScript = ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../scripts/start-controller.ps1'))))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }
$temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $temporaryBase ('VoidAgentWorkplace-controller-transport-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($temporaryBase + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($testRoot)).StartsWith('VoidAgentWorkplace-controller-transport-', [StringComparison]::Ordinal)) { throw 'Unsafe test directory.' }
New-Item -ItemType Directory -Path $testRoot | Out-Null
$script:process = $null
function Receive-Message {
    $read = $script:process.StandardOutput.ReadLineAsync()
    if (-not $read.Wait(15000)) { throw 'Timed out waiting for a protocol response.' }
    $line = $read.GetAwaiter().GetResult()
    if ($null -eq $line) { throw "Unexpected protocol EOF: $($script:process.StandardError.ReadToEnd())" }
    return $line | ConvertFrom-Json -AsHashtable -Depth 100 -DateKind String -NoEnumerate
}
function Send-Message { param($Value) $script:process.StandardInput.WriteLine(($Value | ConvertTo-Json -Compress -Depth 100 -WarningAction Stop)); $script:process.StandardInput.Flush() }
function Call-Tool { param([int]$Id, [string]$Name, $Arguments) Send-Message @{jsonrpc = '2.0'; id = $Id; method = 'tools/call'; params = @{name = $Name; arguments = $Arguments}}; return Receive-Message }
try {
    foreach ($mode in @('recover', 'terminal', 'fidelity', 'numeric')) {
        $root = New-Item -ItemType Directory -Path (Join-Path $testRoot $mode)
        $authority = Join-Path $root.FullName 'authority.txt'
        $unicode = 'A' + [char]::ConvertFromUtf32(0x1F431) + 'BC'
        [IO.File]::WriteAllText($authority, $unicode)
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/controller/observe.ps1') -Destination $root.FullName
        $marker = Join-Path $root.FullName 'marker.txt'
        $policy = @{
            schemaVersion = 1; controllerId = 'transport_fixture'; agentId = 'synthetic'
            limits = @{maxRequests = 20; maxCorrections = 4; maxSeconds = 60; maxOperationSeconds = 5; maxResourceChars = 2}
            resources = @(@{id = 'authority'; path = $authority; sha256 = (Get-FileHash -LiteralPath $authority).Hash.ToLowerInvariant(); requires = @()})
            operations = @(@{
                id = 'finish'; description = 'Write one approved marker.'; handlerPath = 'observe.ps1'; requires = @('authority')
                inputSchema = @{type = 'object'; properties = @{reason = @{type = 'string'; minLength = 1}}; required = @('reason'); additionalProperties = $false}
            })
            completionOperation = 'finish'; context = @{markerPath = $marker}
        }
        $validArguments = @{reason = 'completed'}
        if ($mode -ceq 'numeric') {
            $validArguments.value = 1.25
            $validArguments.largeInteger = 9007199254740993L
            $policy.operations[0].inputSchema.properties.value = @{type = 'number'; const = 1.25}
            $policy.operations[0].inputSchema.properties.largeInteger = @{type = 'integer'}
            $policy.operations[0].inputSchema.required += @('value', 'largeInteger')
            $policy.context.exactNumber = 1.25
        }
        if ($mode -ceq 'fidelity') {
            $validArguments.reason = '2026-01-01T00:00:00.000Z'
            $policy.operations[0].inputSchema.properties.reason.const = $validArguments.reason
            $deepContext = @{leaf = 'context-leaf'}
            $deepPayload = 'payload-leaf'
            $deepSchema = @{type = 'string'}
            for ($depth = 0; $depth -lt 35; $depth++) {
                $deepContext = @{level = $deepContext}
                $deepPayload = ,$deepPayload
                $deepSchema = @{type = 'array'; items = $deepSchema}
            }
            $policy.context.deep = $deepContext
            $validArguments.payload = $deepPayload
            $policy.operations[0].inputSchema.properties.payload = $deepSchema
            $policy.operations[0].inputSchema.required += 'payload'
        }
        $policyPath = Join-Path $root.FullName 'policy.json'
        $policy | ConvertTo-Json -Depth 64 | Set-Content -LiteralPath $policyPath -Encoding utf8NoBOM
        $evidence = Join-Path $root.FullName 'evidence'
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $start.UseShellExecute = $false; $start.CreateNoWindow = $true
        $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
        foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $ControllerScript, '-PolicyPath', $policyPath, '-EvidenceDirectory', $evidence)) { $start.ArgumentList.Add($argument) }
        $script:process = [Diagnostics.Process]::new(); $script:process.StartInfo = $start
        $script:process.Start() | Out-Null
        Send-Message @{jsonrpc = '2.0'; id = 1; method = 'tools/list'}
        Assert-Equal -32002 (Receive-Message).error.code 'Tools available before initialization.'
        Send-Message @{}
        Assert-Equal -32600 (Receive-Message).error.code 'Malformed request killed the transport.'
        $script:process.StandardInput.WriteLine('{'); $script:process.StandardInput.Flush()
        Assert-Equal -32700 (Receive-Message).error.code 'Malformed JSON was not isolated.'
        Send-Message @{jsonrpc = '2.0'; id = 2; method = 'initialize'; params = @{}}
        Assert-Equal -32602 (Receive-Message).error.code 'Malformed initialization was accepted.'
        Send-Message @{jsonrpc = '2.0'; id = 2; method = 'initialize'; params = @{protocolVersion = '2025-06-18'; capabilities = @{}; clientInfo = @{name = 'synthetic'; version = '1'}}}
        Assert-Equal '2025-06-18' (Receive-Message).result.protocolVersion 'Wrong MCP version.'
        Send-Message @{jsonrpc = '2.0'; method = 'notifications/initialized'}
        Send-Message @{jsonrpc = '2.0'; id = 3; method = 'tools/list'}
        Assert-Equal 3 (Receive-Message).result.tools.Count 'Wrong tool catalog.'
        if ($mode -cne 'terminal') {
            $reply = Call-Tool 4 finish $validArguments
            Assert-True $reply.result.isError 'Premature operation was reported successful.'
            Assert-Equal 'prerequisite_missing' $reply.result.structuredContent.code 'Missing recovery guidance.'
            Assert-True (-not (Test-Path -LiteralPath $marker)) 'Premature request had effects.'
            $offset = 0; $served = ''
            do {
                $reply = Call-Tool 5 controller_read @{resourceId = 'authority'; offset = $offset}
                Assert-Equal 'resource_read' $reply.result.structuredContent.code 'Resource read failed.'
                $data = $reply.result.structuredContent.data
                $served += $data.content; $offset = $data.nextOffset
            } until ($data.complete)
            Assert-Equal $unicode $served 'Unicode content was corrupted across protocol chunks.'
            $wrappedRequest = '[{"jsonrpc":"2.0","id":50,"method":"tools/call","params":{"name":"finish","arguments":{"reason":"wrapped"}}}]'
            $script:process.StandardInput.WriteLine($wrappedRequest); $script:process.StandardInput.Flush()
            Assert-Equal -32600 (Receive-Message).error.code 'Singleton-array request was treated as an object.'
            Assert-True (-not (Test-Path -LiteralPath $marker)) 'Wrapped request dispatched an effect.'
            $reply = Call-Tool 51 finish (,$validArguments)
            Assert-Equal 'invalid_arguments' $reply.result.structuredContent.code 'Singleton-array arguments were unwrapped.'
            Assert-True (-not (Test-Path -LiteralPath $marker)) 'Wrapped arguments dispatched an effect.'
            if ($mode -ceq 'fidelity') {
                $different = $validArguments.Clone()
                $different.reason = '2026-01-01T00:00:00Z'
                $reply = Call-Tool 52 finish $different
                Assert-Equal 'invalid_arguments' $reply.result.structuredContent.code 'Timestamp parsing weakened a string constant.'
                Assert-True (-not (Test-Path -LiteralPath $marker)) 'A different string spelling dispatched an effect.'
            }
            if ($mode -ceq 'numeric') {
                $rawRequest = '{"jsonrpc":"2.0","id":53,"method":"tools/call","params":{"name":"finish","arguments":{"reason":"rounded","value":1.0000000000000001,"largeInteger":9007199254740993}}}'
                $script:process.StandardInput.WriteLine($rawRequest); $script:process.StandardInput.Flush()
                Assert-Equal -32700 (Receive-Message).error.code 'Lossy numeric request was admitted.'
                Assert-True (-not (Test-Path -LiteralPath $marker)) 'Lossy numeric request dispatched an effect.'
                $different = $validArguments.Clone(); $different.value = 1
                $reply = Call-Tool 54 finish $different
                Assert-Equal 'invalid_arguments' $reply.result.structuredContent.code 'Exact numeric constant was weakened.'
                Assert-True (-not (Test-Path -LiteralPath $marker)) 'Disallowed numeric value dispatched an effect.'
            }
            $reply = Call-Tool 6 finish $validArguments
            Assert-Equal 'completed' $reply.result.structuredContent.status 'Recovered session did not complete.'
            Assert-Equal 'pending_independent_review' $reply.result.structuredContent.acceptanceStatus 'Transport granted acceptance.'
            Assert-Equal $validArguments.reason ([IO.File]::ReadAllText($marker).Trim()) 'Approved effect was not observed exactly.'
            if ($mode -ceq 'numeric') {
                $inputFile = Join-Path $evidence "request-$($reply.result.structuredContent.requestNumber)/input.json"
                $observedInput = Get-Content -Raw -LiteralPath $inputFile | ConvertFrom-Json -AsHashtable
                Assert-Equal 1.25 $observedInput.value 'Exact decimal changed in handler input.'
                Assert-Equal 9007199254740993L $observedInput.largeInteger 'Exact large integer changed in handler input.'
                $observedContext = Get-Content -Raw -LiteralPath ($marker + '.context.json') | ConvertFrom-Json -AsHashtable
                Assert-Equal 1.25 $observedContext.exactNumber 'Exact decimal changed in frozen context.'
            }
            if ($mode -ceq 'fidelity') {
                $observedContext = (Get-Content -Raw -LiteralPath ($marker + '.context.json') | ConvertFrom-Json -AsHashtable -DateKind String).deep
                $inputFile = Join-Path $evidence "request-$($reply.result.structuredContent.requestNumber)/input.json"
                $observedPayload = (Get-Content -Raw -LiteralPath $inputFile | ConvertFrom-Json -AsHashtable -DateKind String).payload
                for ($depth = 0; $depth -lt 35; $depth++) {
                    $observedContext = $observedContext.level
                    Assert-True ($observedPayload -is [array] -and $observedPayload.Count -eq 1) 'Nested input array was truncated or unwrapped.'
                    $observedPayload = $observedPayload[0]
                }
                Assert-Equal 'context-leaf' $observedContext.leaf 'Deep context was truncated.'
                Assert-Equal 'payload-leaf' $observedPayload 'Deep arguments were truncated.'
            }
        }
        else {
            $reply = Call-Tool 4 shell @{command = 'anything'}
            Assert-Equal -32602 $reply.error.code 'Unknown native tool did not return a protocol error.'
            Assert-Equal 'unknown_operation' $reply.error.data.code 'Scope denial lost its cause.'
            # Send the next request immediately; the same process must latch the terminal state.
            $reply = Call-Tool 5 finish @{reason = 'queued'}
            Assert-Equal 'session_terminal' $reply.result.structuredContent.code 'Queued request escaped terminal state.'
            Assert-True (-not (Test-Path -LiteralPath $marker)) 'Terminal session produced effects.'
        }
        $script:process.StandardInput.Close()
        Assert-True ($script:process.WaitForExit(10000)) 'Transport did not close on EOF.'
        Assert-Equal 0 $script:process.ExitCode "Transport failed: $($script:process.StandardError.ReadToEnd())"
        $state = Get-Content -Raw -LiteralPath (Join-Path $evidence 'state.json') | ConvertFrom-Json
        Assert-Equal 'pending_independent_review' $state.acceptanceStatus 'Persisted state granted acceptance.'
        $script:process.Dispose(); $script:process = $null
    }
    Write-Output "PASS: $script:assertions controller transport author assertions (no native agents invoked)"
}
finally {
    if ($null -ne $script:process) {
        if (-not $script:process.HasExited) { $script:process.Kill($true); $script:process.WaitForExit(5000) | Out-Null }
        $script:process.Dispose()
    }
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
