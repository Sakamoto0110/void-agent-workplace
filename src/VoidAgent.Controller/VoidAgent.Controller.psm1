#requires -Version 7.5
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Workplace/VoidAgent.Workplace.psm1')
Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Binding/VoidAgent.Binding.psm1')
Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Filesystem/VoidAgent.Filesystem.psm1')
Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Contracts/VoidAgent.Contracts.psm1')
Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Versioning/VoidAgent.Versioning.psm1')
Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Activation/VoidAgent.Activation.psm1')
$script:sessions = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$script:runtimeRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))

. (Join-Path $PSScriptRoot 'WorkplaceGovernance.ps1')

function ConvertFrom-VoidAgentControllerJson {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)
    # PowerShell alone permits comments, unwraps arrays, and normally parses dates.
    # Preserve the original root kind and reject conversions that change JSON values.
    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.MaxDepth = 64
    $document = [Text.Json.JsonDocument]::Parse($Json, $options)
    try {
        $value = ConvertFrom-Json -InputObject $Json -AsHashtable -NoEnumerate -DateKind String -Depth 64 -ErrorAction Stop
        $roundTripJson = ConvertTo-Json -InputObject $value -Depth 100 -Compress -WarningAction Stop
        $roundTrip = [Text.Json.JsonDocument]::Parse($roundTripJson, $options)
        try {
            # DeepEquals compares decimal numeric values without rounding. A valid
            # JSON number may still be unsupported by PowerShell's representation.
            if (-not [Text.Json.JsonElement]::DeepEquals($document.RootElement, $roundTrip.RootElement)) {
                throw 'JSON value cannot be represented without loss by the controller runtime.'
            }
        }
        finally { $roundTrip.Dispose() }
        return [pscustomobject]@{
            Kind = $document.RootElement.ValueKind.ToString()
            Value = $value
        }
    }
    finally { $document.Dispose() }
}

function Assert-ControllerFile {
    param([string]$Path)
    if (-not [IO.Path]::IsPathFullyQualified($Path)) { throw "Expected an absolute input path: '$Path'." }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSIsContainer) { throw "Expected an input file: '$Path'." }
    while ($null -ne $item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Reparse points are not supported in controller inputs: '$Path'."
        }
        $item = if ($item -is [IO.FileInfo]) { $item.Directory } else { $item.Parent }
    }
}

function Add-ControllerPin {
    param($Session, [string]$Path, [string]$ExpectedHash)
    $fullPath = [IO.Path]::GetFullPath($Path)
    Assert-ControllerFile $fullPath
    $hash = Get-VoidAgentFileHash -Path $fullPath
    if ($ExpectedHash -and $hash -cne $ExpectedHash) { throw "Input hash mismatch: '$fullPath'." }
    $Session.pins[$fullPath] = $hash
    return $hash
}

function Assert-ControllerPins {
    param($Session)
    foreach ($pin in $Session.pins.GetEnumerator()) {
        Assert-ControllerFile $pin.Key
        if ((Get-VoidAgentFileHash -Path $pin.Key) -cne $pin.Value) {
            throw "Pinned input changed: '$($pin.Key)'."
        }
    }
}

function Write-ControllerEvent {
    param($Session, $Event)
    $Event['atUtc'] = [DateTime]::UtcNow.ToString('o')
    $Session.writer.WriteLine(($Event | ConvertTo-Json -Depth 100 -Compress -WarningAction Stop))
    $Session.writer.Flush()
    $Session.writer.BaseStream.Flush($true)
}

function Get-ControllerSession {
    param([string]$SessionId)
    if (-not $script:sessions.ContainsKey($SessionId)) { throw 'Unknown or closed controller session.' }
    return $script:sessions[$SessionId]
}

function Get-ControllerNextActions {
    param($Session)
    if ($Session.status -cne 'active') { return }
    foreach ($node in $Session.nodes.Values) {
        if ($Session.completed.Contains($node.id)) { continue }
        if (@($node.requires | Where-Object { -not $Session.completed.Contains($_) }).Count) { continue }
        if ($node.kind -ceq 'resource') {
            $action = @{ operation = 'controller_read'; arguments = @{ resourceId = $node.id; offset = $node.offset } }
            if ($node.Contains('authority')) { $action['authority'] = $node.authority }
            $action
        }
        else { @{ operation = $node.id; inputSchema = $node.inputSchema } }
    }
}

function New-ControllerResponse {
    param($Session, [string]$Code, [string]$Disposition, [string]$Message, $Details = @{}, $Data = @{})
    return [ordered]@{
        schemaVersion = 1
        controllerId = $Session.policy.controllerId
        requestNumber = $Session.requests
        status = $Session.status
        code = $Code
        disposition = $Disposition
        message = $Message
        details = $Details
        data = $Data
        nextActions = @(Get-ControllerNextActions $Session)
        budgets = @{
            requestCount = $Session.requests; requestLimit = $Session.policy.limits.maxRequests
            correctionCount = $Session.corrections; correctionLimit = $Session.policy.limits.maxCorrections
            elapsedSeconds = $Session.clock.Elapsed.TotalSeconds; secondsLimit = $Session.policy.limits.maxSeconds
        }
        acceptanceStatus = 'pending_independent_review'
    }
}

function Stop-ControllerRequest {
    param($Session, [string]$Code, [string]$Message, $Details = @{})
    $Session.status = 'failed'
    $Session.terminalCode = $Code
    return New-ControllerResponse $Session $Code 'terminal' $Message $Details
}

function Repair-ControllerRequest {
    param($Session, [string]$Code, [string]$Message, $Details = @{})
    $Session.corrections++
    if ($Session.corrections -gt $Session.policy.limits.maxCorrections) {
        return Stop-ControllerRequest $Session 'correction_limit' 'Correction budget exhausted.' @{
            cause = $Code; causeDetails = $Details
        }
    }
    return New-ControllerResponse $Session $Code 'recoverable' $Message $Details
}

function New-VoidAgentController {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PolicyPath,
        [Parameter(Mandatory)][string]$EvidenceDirectory,
        [string]$TransportPath
    )
    $ErrorActionPreference = 'Stop'
    $policyPathFull = [IO.Path]::GetFullPath($PolicyPath)
    Assert-ControllerFile $policyPathFull
    $policyHash = Get-VoidAgentFileHash $policyPathFull
    $policyText = (Read-VoidAgentJsonFile $policyPathFull).Text
    $parsedPolicy = ConvertFrom-VoidAgentControllerJson -Json $policyText
    if ($parsedPolicy.Kind -cne 'Object') { throw 'Controller policy must be a JSON object.' }
    $schemaPath = Join-Path $script:runtimeRoot 'schemas/platform/controller-policy.schema.json'
    if (-not ($policyText | Test-Json -SchemaFile $schemaPath -ErrorAction Stop)) { throw 'Invalid controller policy.' }
    $policy = $parsedPolicy.Value
    $session = @{
        policy = $policy; nodes = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        pins = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        completed = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        requests = 0; corrections = 0; status = 'active'; terminalCode = $null
        clock = [Diagnostics.Stopwatch]::StartNew(); busy = $false; writer = $null; lease = $null
        root = [IO.Path]::GetFullPath($EvidenceDirectory)
    }
    Add-ControllerPin $session $policyPathFull $policyHash | Out-Null
    Add-ControllerPin $session $schemaPath | Out-Null
    Add-ControllerPin $session (Join-Path $script:runtimeRoot 'version.json') | Out-Null
    if ($TransportPath) { Add-ControllerPin $session $TransportPath | Out-Null }
    # Runtime provenance is evidence, not a claim that the runtime qualified itself.
    foreach ($directory in @('src', 'schemas', 'capabilities')) {
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:runtimeRoot $directory) -Recurse -File) {
            Add-ControllerPin $session $file.FullName | Out-Null
        }
    }
    $governance = if ($policy.Contains('workplace')) { Get-ControllerWorkplaceGovernance $session }
    $governanceResources = @()
    if ($null -ne $governance) { $governanceResources = @($governance.resources) }
    foreach ($resource in @($policy.resources) + $governanceResources) {
        Assert-ControllerFile $resource.path
        Add-ControllerPin $session $resource.path $resource.sha256 | Out-Null
        $bytes = [IO.File]::ReadAllBytes($resource.path)
        $servedHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        if ($servedHash -cne $resource.sha256) { throw 'Resource changed while loading its content.' }
        $offset = if ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) { 3 } else { 0 }
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes, $offset, $bytes.Length - $offset)
        $resource['kind'] = 'resource'; $resource['text'] = $text; $resource['offset'] = 0
        if ($resource.id -cin @('controller_read', 'controller_status') -or $session.nodes.ContainsKey($resource.id)) {
            throw "Duplicate or reserved node ID '$($resource.id)'."
        }
        $session.nodes.Add($resource.id, $resource)
    }
    foreach ($operation in $policy.operations) {
        if ($operation.id -cin @('controller_read', 'controller_status') -or $session.nodes.ContainsKey($operation.id)) {
            throw "Duplicate or reserved node ID '$($operation.id)'."
        }
        if ($operation.inputSchema.type -cne 'object') { throw 'Operation arguments must be a closed object.' }
        if ($null -ne $governance) {
            $operation.requires = @((@($operation.requires) + @($governanceResources | ForEach-Object id)) | Select-Object -Unique)
        }
        $handler = Resolve-VoidAgentContainedPath -Root (Split-Path $policyPathFull) -RelativePath $operation.handlerPath
        Add-ControllerPin $session $handler | Out-Null
        $operation['kind'] = 'operation'; $operation['sourceHandler'] = $handler
        $session.nodes.Add($operation.id, $operation)
    }
    if (-not $session.nodes.ContainsKey($policy.completionOperation) -or
        $session.nodes[$policy.completionOperation].kind -cne 'operation') { throw 'Missing completion operation.' }
    foreach ($node in $session.nodes.Values) {
        foreach ($dependency in $node.requires) {
            if (-not $session.nodes.ContainsKey($dependency)) { throw "Unknown prerequisite '$dependency'." }
        }
    }
    $visited = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    while ($visited.Count -lt $session.nodes.Count) {
        $previous = $visited.Count
        foreach ($node in $session.nodes.Values) {
            if (@($node.requires | Where-Object { -not $visited.Contains($_) }).Count -eq 0) {
                $visited.Add($node.id) | Out-Null
            }
        }
        if ($previous -eq $visited.Count) { throw 'Cyclic controller prerequisites.' }
    }
    $closure = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($policy.completionOperation)
    while ($pending.Count) {
        $id = $pending.Pop()
        if ($closure.Add($id)) { foreach ($dependency in $session.nodes[$id].requires) { $pending.Push($dependency) } }
    }
    if ($closure.Count -ne $session.nodes.Count) { throw 'Completion must require every policy node.' }
    Assert-ControllerPins $session
    if (Test-Path -LiteralPath $session.root) { throw 'Evidence directory already exists; sessions cannot resume or overwrite it.' }
    New-Item -ItemType Directory -Path $session.root | Out-Null
    try {
        $session.lease = [IO.File]::Open((Join-Path $session.root 'session.lock'), 'CreateNew', 'ReadWrite', 'None')
        $inputs = New-Item -ItemType Directory -Path (Join-Path $session.root 'inputs')
        $policyCopy = Join-Path $inputs.FullName 'policy.json'
        Copy-Item -LiteralPath $policyPathFull -Destination $policyCopy
        Add-ControllerPin $session $policyCopy $policyHash | Out-Null
        $session.contextPath = Join-Path $inputs.FullName 'context.json'
        Write-VoidAgentJsonFile $session.contextPath $policy.context -Depth 100 -WarningAction Stop | Out-Null
        Add-ControllerPin $session $session.contextPath | Out-Null
        foreach ($node in $session.nodes.Values) {
            if ($node.kind -ceq 'operation') {
                $node['handler'] = Join-Path $inputs.FullName ($node.id + '.ps1')
                Copy-Item -LiteralPath $node.sourceHandler -Destination $node.handler
                Add-ControllerPin $session $node.handler $session.pins[$node.sourceHandler] | Out-Null
            }
        }
        $stream = [IO.File]::Open((Join-Path $session.root 'events.jsonl'), 'CreateNew', 'Write', 'Read')
        $session.writer = [IO.StreamWriter]::new($stream, [Text.UTF8Encoding]::new($false))
        Assert-ControllerPins $session
        $version = Read-VoidAgentVersion -Path (Join-Path $script:runtimeRoot 'version.json')
        $started = @{
            event = 'session_started'; controllerId = $policy.controllerId; agentId = $policy.agentId
            platformVersion = $version.version; policyPath = $policyPathFull; policySha256 = $policyHash
            inputs = @($session.pins.GetEnumerator() | ForEach-Object { @{path = $_.Key; sha256 = $_.Value} })
            acceptanceStatus = 'pending_independent_review'
        }
        if ($null -ne $governance) {
            $started['workplaceGovernance'] = @{
                workplaceId = $governance.workplaceId; workplaceRevision = $governance.workplaceRevision
                authority = @($governanceResources | ForEach-Object { @{ id = $_.id; path = $_.path; origin = $_.authority } })
            }
        }
        Write-ControllerEvent $session $started
        Write-VoidAgentJsonFile (Join-Path $session.root 'state.json') (New-ControllerResponse $session 'ready' 'success' 'Controller initialized.') -Depth 100 -WarningAction Stop | Out-Null
        $sessionId = [Guid]::NewGuid().ToString('N')
        $script:sessions.Add($sessionId, $session)
        return $sessionId
    }
    catch {
        if ($null -ne $session.writer) { $session.writer.Dispose() }
        if ($null -ne $session.lease) { $session.lease.Dispose() }
        throw
    }
}

function Get-VoidAgentControllerTools {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionId)
    $session = Get-ControllerSession $SessionId
    @{
        name = 'controller_status'; description = 'Report controller state and allowed next actions. This call consumes request budget.'
        inputSchema = @{type = 'object'; properties = @{}; required = @(); additionalProperties = $false}
    }
    @{
        name = 'controller_read'; description = 'Read a pinned resource by ID and contiguous character offset. Follow nextOffset until complete.'
        inputSchema = @{
            type = 'object'; properties = @{
                resourceId = @{type = 'string'; minLength = 1}
                offset = @{type = 'integer'; minimum = 0}
            }; required = @('resourceId', 'offset'); additionalProperties = $false
        }
    }
    foreach ($node in $session.nodes.Values) {
        if ($node.kind -ceq 'operation') {
            @{ name = $node.id; description = $node.description; inputSchema = $node.inputSchema }
        }
    }
}

function Invoke-ControllerHandler {
    param($Session, $Node, $Arguments)
    $callRoot = Join-Path $Session.root ('request-' + $Session.requests)
    New-Item -ItemType Directory -Path $callRoot | Out-Null
    $inputPath = Join-Path $callRoot 'input.json'
    $outputPath = Join-Path $callRoot 'output.json'
    Write-VoidAgentJsonFile $inputPath $Arguments -Depth 100 -WarningAction Stop | Out-Null
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $start.UseShellExecute = $false; $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    $start.WorkingDirectory = $callRoot
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $Node.handler,
        '-InputPath', $inputPath, '-ContextPath', $Session.contextPath, '-OutputPath', $outputPath)) {
        $start.ArgumentList.Add($argument)
    }
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $start
    $stdout = [IO.File]::Create((Join-Path $callRoot 'stdout.log'))
    $stderr = [IO.File]::Create((Join-Path $callRoot 'stderr.log'))
    $drainCancellation = [Threading.CancellationTokenSource]::new()
    try {
        if (-not $process.Start()) { throw 'Handler process did not start.' }
        $remaining = $Session.policy.limits.maxSeconds - $Session.clock.Elapsed.TotalSeconds
        $milliseconds = [int][Math]::Max(0, [Math]::Min($remaining, $Session.policy.limits.maxOperationSeconds) * 1000)
        $drainCancellation.CancelAfter($milliseconds + 5000)
        $outTask = $process.StandardOutput.BaseStream.CopyToAsync($stdout, 81920, $drainCancellation.Token)
        $errTask = $process.StandardError.BaseStream.CopyToAsync($stderr, 81920, $drainCancellation.Token)
        if (-not $process.WaitForExit($milliseconds)) {
            $process.Kill($true)
            if (-not $process.WaitForExit(5000)) { throw 'Handler did not exit after termination.' }
            $code = if ($remaining -le $Session.policy.limits.maxOperationSeconds) { 'time_limit' } else { 'handler_timeout' }
            return @{ code = $code; message = 'Handler timed out; effects are uncertain.' }
        }
        if ($process.ExitCode -ne 0) {
            return @{ code = 'handler_failed'; message = 'Handler failed; effects are uncertain.'; exitCode = $process.ExitCode }
        }
        if (-not (Test-Path -LiteralPath $outputPath -PathType Leaf) -or (Get-Item -LiteralPath $outputPath).Length -gt 1048576) {
            return @{ code = 'handler_result_invalid'; message = 'Handler result is missing or too large; effects are uncertain.' }
        }
        try {
            $parsedResult = ConvertFrom-VoidAgentControllerJson -Json (Read-VoidAgentJsonFile $outputPath).Text
            if ($parsedResult.Kind -cne 'Object') { throw 'Handler result must be a JSON object.' }
            $result = $parsedResult.Value
        }
        catch { return @{ code = 'handler_result_invalid'; message = 'Handler result is not a JSON object; effects are uncertain.' } }
        return @{ code = 'ok'; data = $result; outputPath = $outputPath; sha256 = Get-VoidAgentFileHash $outputPath }
    }
    finally {
        # Redirected streams are drained concurrently, avoiding pipe deadlocks.
        try {
            if ($null -ne (Get-Variable outTask -ErrorAction SilentlyContinue)) { $outTask.GetAwaiter().GetResult() | Out-Null }
            if ($null -ne (Get-Variable errTask -ErrorAction SilentlyContinue)) { $errTask.GetAwaiter().GetResult() | Out-Null }
        }
        finally { $drainCancellation.Dispose(); $stdout.Dispose(); $stderr.Dispose(); $process.Dispose() }
    }
}

function Invoke-ControllerRequest {
    param($Session, [string]$Operation, $Arguments)
    if ($Session.status -cne 'active') {
        return New-ControllerResponse $Session 'session_terminal' 'terminal' 'No further operations are permitted.' @{ cause = $Session.terminalCode }
    }
    if ($Session.requests -gt $Session.policy.limits.maxRequests) {
        return Stop-ControllerRequest $Session 'request_limit' 'Request budget exhausted.'
    }
    if ($Session.clock.Elapsed.TotalSeconds -ge $Session.policy.limits.maxSeconds) {
        return Stop-ControllerRequest $Session 'time_limit' 'Session time limit exhausted.'
    }
    try { Assert-ControllerPins $Session }
    catch { return Stop-ControllerRequest $Session 'input_changed' $_.Exception.Message }
    $tool = @(Get-VoidAgentControllerTools -SessionId $Session.id | Where-Object { $_.name -ceq $Operation })
    if ($tool.Count -ne 1) { return Stop-ControllerRequest $Session 'unknown_operation' 'Operation is outside the configured catalog.' }
    try {
        $json = ConvertTo-Json -InputObject $Arguments -Depth 100 -Compress -WarningAction Stop
        $schema = ConvertTo-Json -InputObject $tool[0].inputSchema -Depth 100 -Compress -WarningAction Stop
        if (-not ($json | Test-Json -Schema $schema -ErrorAction Stop)) { throw 'Invalid arguments.' }
    }
    catch { return Repair-ControllerRequest $Session 'invalid_arguments' 'Arguments do not match the tool schema.' @{ operation = $Operation } }
    if ($Operation -ceq 'controller_status') {
        return New-ControllerResponse $Session 'status' 'success' 'Controller progress.' @{ completed = @($Session.completed) }
    }
    if ($Operation -ceq 'controller_read') {
        if (-not $Session.nodes.ContainsKey($Arguments.resourceId) -or $Session.nodes[$Arguments.resourceId].kind -cne 'resource') {
            return Stop-ControllerRequest $Session 'unknown_resource' 'Resource is outside the configured catalog.'
        }
        $node = $Session.nodes[$Arguments.resourceId]
    }
    else { $node = $Session.nodes[$Operation] }
    $missing = @($node.requires | Where-Object { -not $Session.completed.Contains($_) })
    if ($missing.Count) {
        return Repair-ControllerRequest $Session 'prerequisite_missing' 'Complete the prerequisite actions, then retry this operation.' @{ missing = $missing }
    }
    if ($node.kind -ceq 'resource') {
        if ($Arguments.offset -gt $node.offset -or $Arguments.offset -gt $node.text.Length -or
            ($Arguments.offset -lt $node.text.Length -and [char]::IsLowSurrogate($node.text[$Arguments.offset]))) {
            return Repair-ControllerRequest $Session 'invalid_offset' 'Content cannot be skipped.' @{ nextOffset = $node.offset }
        }
        $count = [Math]::Min($Session.policy.limits.maxResourceChars, $node.text.Length - $Arguments.offset)
        if ($count -gt 0 -and [char]::IsHighSurrogate($node.text[$Arguments.offset + $count - 1])) { $count-- }
        $content = $node.text.Substring($Arguments.offset, $count)
        $node.offset = [Math]::Max($node.offset, $Arguments.offset + $count)
        $complete = $node.offset -eq $node.text.Length
        if ($complete) { $Session.completed.Add($node.id) | Out-Null }
        return New-ControllerResponse $Session 'resource_read' 'success' 'Pinned content delivered.' @{} @{
            resourceId = $node.id; sha256 = $node.sha256; offset = $Arguments.offset
            nextOffset = $node.offset; totalChars = $node.text.Length; complete = $complete; content = $content
        }
    }
    if ($Session.completed.Contains($node.id)) {
        return Repair-ControllerRequest $Session 'already_completed' 'Operation already completed; its handler was not invoked again.'
    }
    if ($Session.policy.Contains('workplace') -and $Session.policy.workplace) {
        try {
            Assert-VoidAgentActivationAllowsWork -Path $Session.policy.workplace.path -RuntimeRoot $script:runtimeRoot
            foreach ($root in $Session.workplaceProjectRoots) {
                Assert-VoidAgentActivationAllowsWork -Path $root -RuntimeRoot $script:runtimeRoot
            }
        } catch {
            return Repair-ControllerRequest $Session 'activation_held' $_.Exception.Message @{}
        }
    }
    $result = Invoke-ControllerHandler $Session $node $Arguments
    if ($result.code -cne 'ok') {
        $details = @{effects = 'uncertain'; artifactDirectory = (Join-Path $Session.root ('request-' + $Session.requests))}
        if ($result.ContainsKey('exitCode')) { $details.exitCode = $result.exitCode }
        return Stop-ControllerRequest $Session $result.code $result.message $details
    }
    if ($Session.clock.Elapsed.TotalSeconds -ge $Session.policy.limits.maxSeconds) {
        return Stop-ControllerRequest $Session 'time_limit' 'Session time limit exceeded after dispatch; effects require review.'
    }
    try { Assert-ControllerPins $Session }
    catch { return Stop-ControllerRequest $Session 'input_changed' $_.Exception.Message @{ afterDispatch = $true } }
    $Session.completed.Add($node.id) | Out-Null
    if ($node.id -ceq $Session.policy.completionOperation) { $Session.status = 'completed'; $Session.terminalCode = 'graph_completed' }
    return New-ControllerResponse $Session 'operation_completed' 'success' 'Configured handler completed; independent acceptance remains pending.' @{
        outputPath = $result.outputPath; sha256 = $result.sha256
    } $result.data
}

function Invoke-VoidAgentController {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionId,
        [Parameter(Mandatory)][string]$Operation,
        $Arguments = @{}
    )
    $ErrorActionPreference = 'Stop'
    $session = Get-ControllerSession $SessionId
    if ($session.busy) { throw 'Controller dispatch is serial; reentrant invocation is not permitted.' }
    $session.busy = $true; $session['id'] = $SessionId; $session.requests++
    try {
        Write-ControllerEvent $session @{ event = 'request'; number = $session.requests; operation = $Operation; arguments = $Arguments }
        try { $result = Invoke-ControllerRequest $session $Operation $Arguments }
        catch { $result = Stop-ControllerRequest $session 'controller_error' $_.Exception.Message @{ effects = 'unknown_if_dispatched' } }
        Write-ControllerEvent $session @{ event = 'result'; number = $session.requests; result = $result }
        Write-VoidAgentJsonFile (Join-Path $session.root 'state.json') $result -Depth 100 -WarningAction Stop | Out-Null
        return $result
    }
    catch {
        $session.status = 'failed'; $session.terminalCode = 'evidence_write_failed'
        throw 'Controller evidence write failed; no further effects are permitted. Inspect the ledger for uncertain effects.'
    }
    finally { $session.busy = $false }
}

function Close-VoidAgentController {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionId)
    $session = Get-ControllerSession $SessionId
    try {
        if ($session.status -ceq 'active') { $session.status = 'failed'; $session.terminalCode = 'session_closed_incomplete' }
        $state = New-ControllerResponse $session $session.terminalCode 'terminal' 'Controller transport closed.'
        Write-ControllerEvent $session @{ event = 'session_closed'; result = $state }
        Write-VoidAgentJsonFile (Join-Path $session.root 'state.json') $state -Depth 100 -WarningAction Stop | Out-Null
    }
    finally {
        $session.writer.Dispose(); $session.lease.Dispose(); $session.clock.Stop()
        $script:sessions.Remove($SessionId) | Out-Null
    }
}

Export-ModuleMember -Function @('New-VoidAgentController', 'Get-VoidAgentControllerTools', 'Invoke-VoidAgentController', 'Close-VoidAgentController', 'ConvertFrom-VoidAgentControllerJson')
