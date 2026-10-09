# Author development tests. Passing assertions do not independently qualify the controller.
[CmdletBinding()]
param([string]$InfrastructureRoot = ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $InfrastructureRoot 'src/VoidAgent.Controller/VoidAgent.Controller.psm1') -Force
$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }
$temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $temporaryBase ('VoidAgentWorkplace-controller-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($temporaryBase + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($testRoot)).StartsWith('VoidAgentWorkplace-controller-tests-', [StringComparison]::Ordinal)) { throw 'Unsafe test directory.' }
New-Item -ItemType Directory -Path $testRoot | Out-Null
$script:counter = 0
$script:openSessions = [Collections.Generic.List[string]]::new()
function New-Fixture {
    $script:counter++
    $root = New-Item -ItemType Directory -Path (Join-Path $testRoot $script:counter)
    Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures/controller/*.ps1') -Destination $root.FullName
    $textPath = Join-Path $root.FullName 'authority.txt'
    [IO.File]::WriteAllText($textPath, 'Read this complete authority first.')
    $policy = @{
        schemaVersion = 1; controllerId = 'synthetic'; agentId = 'synthetic'
        limits = @{maxRequests = 30; maxCorrections = 5; maxSeconds = 60; maxOperationSeconds = 10; maxResourceChars = 12}
        resources = @(@{id = 'authority'; path = $textPath; sha256 = (Get-FileHash -LiteralPath $textPath).Hash.ToLowerInvariant(); requires = @()})
        operations = @(
            @{id = 'observe'; description = 'Record one observation.'; handlerPath = 'observe.ps1'; requires = @('authority'); inputSchema = @{
                type = 'object'; properties = @{reason = @{type = 'string'; minLength = 1}}; required = @('reason'); additionalProperties = $false
            }},
            @{id = 'finish'; description = 'Create a canonical workflow record.'; handlerPath = 'workflow.ps1'; requires = @('observe'); inputSchema = @{
                type = 'object'; properties = @{}; required = @(); additionalProperties = $false
            }}
        )
        completionOperation = 'finish'
        context = @{markerPath = (Join-Path $root.FullName 'marker.txt'); workflowPath = (Join-Path $root.FullName 'workflow.json'); runtimeRoot = $InfrastructureRoot}
    }
    return @{root = $root.FullName; policy = $policy; path = (Join-Path $root.FullName 'policy.json'); evidence = (Join-Path $root.FullName 'evidence')}
}
function Start-Fixture {
    param($Fixture)
    $Fixture.policy | ConvertTo-Json -Depth 64 | Set-Content -LiteralPath $Fixture.path -Encoding utf8NoBOM
    $id = New-VoidAgentController -PolicyPath $Fixture.path -EvidenceDirectory $Fixture.evidence
    $script:openSessions.Add($id)
    return $id
}
function Read-Authority {
    param([string]$Id)
    $offset = 0
    do {
        $reply = Invoke-VoidAgentController $Id controller_read @{resourceId = 'authority'; offset = $offset}
        if ($reply.code -cne 'resource_read') { throw "Unexpected resource failure: $($reply | ConvertTo-Json -Depth 10 -Compress)" }
        $offset = $reply.data.nextOffset
    } until ($reply.data.complete)
}
function Assert-PolicyRejected {
    param($Fixture, [string]$Message)
    $rejected = $false
    try { Start-Fixture $Fixture | Out-Null } catch { $rejected = $true }
    Assert-True $rejected $Message
    Assert-True (-not (Test-Path -LiteralPath $Fixture.evidence)) 'Invalid policy created an evidence session.'
}
try {
    $fixture = New-Fixture
    $id = Start-Fixture $fixture
    Assert-Equal 4 @(Get-VoidAgentControllerTools $id).Count 'Catalog mismatch.'
    $reply = Invoke-VoidAgentController $id finish @{}
    Assert-Equal 'prerequisite_missing' $reply.code 'Premature write was not guided.'
    Assert-Equal 'recoverable' $reply.disposition 'Navigation error killed the session.'
    Assert-Equal 'controller_read' $reply.nextActions[0].operation 'Missing actionable guidance.'
    Assert-True (-not (Test-Path -LiteralPath $fixture.policy.context.workflowPath)) 'Premature write had an effect.'
    $reply = Invoke-VoidAgentController $id controller_read @{resourceId = 'authority'; offset = 12}
    Assert-Equal 'invalid_offset' $reply.code 'Skipping content was accepted.'
    $reply = Invoke-VoidAgentController $id controller_read @{resourceId = 'authority'; offset = 0}
    Assert-True (-not $reply.data.complete) 'Partial read granted completion.'
    $reply = Invoke-VoidAgentController $id observe @{reason = 'too early'}
    Assert-Equal 'prerequisite_missing' $reply.code 'Partial read satisfied prerequisites.'
    Assert-True (-not (Test-Path -LiteralPath $fixture.policy.context.markerPath)) 'Partial read permitted effects.'
    Read-Authority $id
    $reply = Invoke-VoidAgentController $id observe @{reason = 'good'; command = 'untrusted'}
    Assert-Equal 'invalid_arguments' $reply.code 'Unexpected input field was accepted.'
    $reply = Invoke-VoidAgentController $id observe @{reason = 'good'}
    Assert-Equal 'operation_completed' $reply.code "Recovery did not invoke the handler: $($reply | ConvertTo-Json -Depth 10 -Compress)"
    Assert-Equal 'good' ([IO.File]::ReadAllText($fixture.policy.context.markerPath).Trim()) 'Expected effect is missing.'
    $reply = Invoke-VoidAgentController $id observe @{reason = 'duplicate'}
    Assert-Equal 'already_completed' $reply.code 'Repeated operation was not rejected.'
    Assert-Equal 1 @([IO.File]::ReadAllLines($fixture.policy.context.markerPath)).Count 'Repeated handler effect.'
    $reply = Invoke-VoidAgentController $id finish @{}
    $handlerError = Get-Content -Raw -LiteralPath (Join-Path $fixture.evidence "request-$($reply.requestNumber)/stderr.log")
    Assert-Equal 'completed' $reply.status "Valid graph did not complete: $($reply.message) $handlerError"
    Assert-Equal 'pending_independent_review' $reply.acceptanceStatus 'Author-controlled run granted acceptance.'
    $record = Get-Content -Raw -LiteralPath $fixture.policy.context.workflowPath | ConvertFrom-Json
    Assert-Equal 'ready' $record.payload.state 'Canonical workflow was not created.'
    $reply = Invoke-VoidAgentController $id observe @{reason = 'after completion'}
    Assert-Equal 'session_terminal' $reply.code 'Terminal session dispatched another request.'
    $events = @(Get-Content -LiteralPath (Join-Path $fixture.evidence 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
    Assert-True (@($events | Where-Object { $_.event -eq 'result' -and $_.result.code -eq 'prerequisite_missing' }).Count -eq 2) 'Recovery erased initial failures.'
    Assert-Equal $events[1].number $events[2].number 'Intent/result sequence mismatch.'
    $reused = $false
    try { New-VoidAgentController $fixture.path $fixture.evidence | Out-Null } catch { $reused = $true }
    Assert-True $reused 'Active evidence directory was reused.'
    Close-VoidAgentController $id; $script:openSessions.Remove($id) | Out-Null
    $reused = $false
    try { New-VoidAgentController $fixture.path $fixture.evidence | Out-Null } catch { $reused = $true }
    Assert-True $reused 'Closed evidence directory was reused.'

    foreach ($kind in @('unknown_operation', 'unknown_resource', 'changed_resource', 'changed_handler', 'changed_context', 'changed_policy', 'request_limit', 'correction_limit', 'time_limit', 'handler_failed', 'handler_timeout', 'partial_failure', 'handler_result_invalid', 'singleton_result', 'comment_result', 'trailing_result', 'lossy_result')) {
        $fixture = New-Fixture
        if ($kind -eq 'request_limit') { $fixture.policy.limits.maxRequests = 1 }
        if ($kind -eq 'correction_limit') { $fixture.policy.limits.maxCorrections = 0 }
        if ($kind -eq 'time_limit') { $fixture.policy.limits.maxSeconds = 1 }
        if ($kind -eq 'handler_failed') { $fixture.policy.operations[0].handlerPath = 'fail.ps1' }
        if ($kind -eq 'handler_timeout') { $fixture.policy.operations[0].handlerPath = 'timeout.ps1'; $fixture.policy.limits.maxOperationSeconds = 1 }
        if ($kind -eq 'partial_failure') { $fixture.policy.operations[0].handlerPath = 'partial-failure.ps1' }
        if ($kind -eq 'handler_result_invalid') { $fixture.policy.operations[0].handlerPath = 'invalid-result.ps1' }
        if ($kind -cin @('singleton_result', 'comment_result', 'trailing_result', 'lossy_result')) {
            $fixture.policy.operations[0].handlerPath = 'invalid-result.ps1'
            $fixture.policy.context.invalidResult = switch ($kind) {
                'singleton_result' { '[{"result":"invalid wrapper"}]' }
                'comment_result' { '{/* invalid JSON */"result":1}' }
                'trailing_result' { '{"result":1,}' }
                'lossy_result' { '{"result":1.0000000000000001}' }
            }
        }
        $id = Start-Fixture $fixture
        $expected = $kind
        switch ($kind) {
            'unknown_operation' { $reply = Invoke-VoidAgentController $id arbitrary_shell @{} }
            'unknown_resource' { $reply = Invoke-VoidAgentController $id controller_read @{resourceId = '../secret'; offset = 0} }
            'changed_resource' { Read-Authority $id; Add-Content -LiteralPath $fixture.policy.resources[0].path -Value 'changed'; $reply = Invoke-VoidAgentController $id observe @{reason = 'stale'}; $expected = 'input_changed' }
            'changed_handler' { Add-Content -LiteralPath (Join-Path $fixture.evidence 'inputs/observe.ps1') -Value '# changed'; $reply = Invoke-VoidAgentController $id controller_status @{}; $expected = 'input_changed' }
            'changed_context' { Add-Content -LiteralPath (Join-Path $fixture.evidence 'inputs/context.json') -Value ' '; $reply = Invoke-VoidAgentController $id controller_status @{}; $expected = 'input_changed' }
            'changed_policy' { Add-Content -LiteralPath $fixture.path -Value ' '; $reply = Invoke-VoidAgentController $id controller_status @{}; $expected = 'input_changed' }
            'request_limit' { Invoke-VoidAgentController $id controller_status @{} | Out-Null; $reply = Invoke-VoidAgentController $id controller_status @{} }
            'correction_limit' { $reply = Invoke-VoidAgentController $id finish @{} }
            'time_limit' { Start-Sleep -Milliseconds 1100; $reply = Invoke-VoidAgentController $id controller_status @{} }
            default { Read-Authority $id; $reply = Invoke-VoidAgentController $id observe @{reason = 'attempt'} }
        }
        if ($kind -eq 'partial_failure') {
            $expected = 'handler_failed'
            Assert-True (Test-Path -LiteralPath $fixture.policy.context.markerPath) 'Partial effect was not observable.'
            Assert-Equal 'uncertain' $reply.details.effects 'Partial failure was represented as effect-free.'
        }
        if ($kind -cin @('singleton_result', 'comment_result', 'trailing_result', 'lossy_result')) { $expected = 'handler_result_invalid' }
        Assert-Equal $expected $reply.code "Wrong cause for $kind."
        Assert-Equal 'failed' $reply.status "$kind did not terminate the session."
        $later = Invoke-VoidAgentController $id finish @{}
        Assert-Equal 'session_terminal' $later.code "$kind allowed a queued call."
        Assert-True (-not (Test-Path -LiteralPath $fixture.policy.context.workflowPath)) "$kind allowed a later effect."
        Close-VoidAgentController $id; $script:openSessions.Remove($id) | Out-Null
    }
    $fixture = New-Fixture
    $fixture.policy.operations[1].handlerPath = 'misleading.ps1'
    $id = Start-Fixture $fixture
    Read-Authority $id
    Invoke-VoidAgentController $id observe @{reason = 'real effect'} | Out-Null
    $reply = Invoke-VoidAgentController $id finish @{}
    Assert-Equal 'completed' $reply.status 'Handler narrative altered execution state.'
    Assert-Equal 'accepted' $reply.data.acceptanceStatus 'Fixture did not return the misleading narrative.'
    Assert-Equal 'pending_independent_review' $reply.acceptanceStatus 'Handler narrative granted independent acceptance.'
    Close-VoidAgentController $id; $script:openSessions.Remove($id) | Out-Null

    $fixture = New-Fixture
    $id = Start-Fixture $fixture
    Read-Authority $id
    $statePath = Join-Path $fixture.evidence 'state.json'
    Remove-Item -LiteralPath $statePath -Force
    New-Item -ItemType Directory -Path $statePath | Out-Null
    $writeFailed = $false
    try { Invoke-VoidAgentController $id observe @{reason = 'effect before persistence failure'} | Out-Null }
    catch { $writeFailed = $_.Exception.Message -like '*evidence write failed*' }
    Assert-True $writeFailed 'Evidence failure was not surfaced.'
    Assert-True (Test-Path -LiteralPath $fixture.policy.context.markerPath) 'Dispatched effect was not inspected.'
    Remove-Item -LiteralPath $statePath -Force
    $reply = Invoke-VoidAgentController $id finish @{}
    Assert-Equal 'session_terminal' $reply.code 'Evidence failure did not latch terminal state.'
    Assert-Equal 'evidence_write_failed' $reply.details.cause 'Evidence failure lost its cause.'
    Assert-True (-not (Test-Path -LiteralPath $fixture.policy.context.workflowPath)) 'Evidence failure allowed a subsequent effect.'
    Close-VoidAgentController $id; $script:openSessions.Remove($id) | Out-Null
    foreach ($kind in @('cycle', 'unknown_dependency', 'orphan', 'duplicate', 'outside_handler', 'relative_resource', 'wrong_hash', 'open_arguments', 'external_schema')) {
        $fixture = New-Fixture
        switch ($kind) {
            'cycle' { $fixture.policy.resources[0].requires = @('finish') }
            'unknown_dependency' { $fixture.policy.operations[0].requires = @('missing') }
            'orphan' { $fixture.policy.operations[1].requires = @('authority') }
            'duplicate' { $fixture.policy.operations[0].id = 'authority' }
            'outside_handler' { $fixture.policy.operations[0].handlerPath = '../observe.ps1' }
            'relative_resource' { $fixture.policy.resources[0].path = 'authority.txt' }
            'wrong_hash' { $fixture.policy.resources[0].sha256 = '0' * 64 }
            'open_arguments' { $fixture.policy.operations[0].inputSchema.additionalProperties = $true }
            'external_schema' { $fixture.policy.operations[0].inputSchema['$ref'] = 'https://example.invalid/schema' }
        }
        Assert-PolicyRejected $fixture "Invalid policy accepted: $kind."
    }
    foreach ($location in @('const', 'context')) {
        $fixture = New-Fixture
        if ($location -ceq 'const') {
            $fixture.policy.operations[0].inputSchema.properties.value = @{type = 'number'; const = '__RAW_NUMBER__'}
        }
        else { $fixture.policy.context.nested = @{value = '__RAW_NUMBER__'} }
        # Keep the decimal literal raw; parsing it in the test would destroy the regression input.
        $rawPolicy = ($fixture.policy | ConvertTo-Json -Depth 64).Replace('"__RAW_NUMBER__"', '1.0000000000000001')
        [IO.File]::WriteAllText($fixture.path, $rawPolicy)
        $rejected = $false
        try { New-VoidAgentController -PolicyPath $fixture.path -EvidenceDirectory $fixture.evidence | Out-Null }
        catch { $rejected = $_.Exception.Message -like '*without loss*' }
        Assert-True $rejected "Lossy numeric $location was admitted."
        Assert-True (-not (Test-Path -LiteralPath $fixture.evidence)) 'Lossy policy created an evidence session.'
        Assert-True (-not (Test-Path -LiteralPath $fixture.policy.context.markerPath)) 'Lossy policy dispatched an effect.'
    }
    Write-Output "PASS: $script:assertions controller author assertions (independent qualification pending)"
}
finally {
    foreach ($id in $script:openSessions) { Close-VoidAgentController $id }
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
