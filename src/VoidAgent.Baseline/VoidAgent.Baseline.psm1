Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Binding\VoidAgent.Binding.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Activation/VoidAgent.Activation.psm1')
$script:baselineRuntimeRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$script:SchemaRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\schemas\baseline'))

function ConvertTo-BaselineJson {
    param($Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [System.Collections.IDictionary]) {
        [string[]]$keys = @($Value.Keys)
        [Array]::Sort($keys, [StringComparer]::Ordinal)
        $parts = foreach ($key in $keys) { (ConvertTo-Json -InputObject $key -Compress) + ':' + (ConvertTo-BaselineJson $Value[$key]) }
        return '{' + ($parts -join ',') + '}'
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        $parts = foreach ($item in $Value) { ConvertTo-BaselineJson $item }
        return '[' + ($parts -join ',') + ']'
    }
    return ConvertTo-Json -InputObject $Value -Depth 64 -Compress
}

function Get-BaselineDigest {
    param($Value)
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-BaselineJson $Value))
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Assert-BaselineShape {
    param($Value, [string]$Schema)
    $json = ConvertTo-BaselineJson $Value
    $valid = $json | Test-Json -SchemaFile (Join-Path $script:SchemaRoot ($Schema + '.schema.json')) -ErrorAction Stop
    if (-not $valid) { throw "baseline_schema_invalid: $Schema" }
}

function Assert-BaselineJsonKeys {
    param([System.Text.Json.JsonElement]$Element)
    if ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $Element.EnumerateObject()) {
            if (-not $names.Add($property.Name)) { throw "baseline_duplicate_property: $($property.Name)" }
            Assert-BaselineJsonKeys $property.Value
        }
    }
    elseif ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
        foreach ($item in $Element.EnumerateArray()) { Assert-BaselineJsonKeys $item }
    }
}

function Read-BaselineJson {
    param([string]$Path, [string]$Schema)
    $raw = (Read-VoidAgentJsonFile -Path $Path).Text
    $options = [System.Text.Json.JsonDocumentOptions]::new()
    $options.MaxDepth = 64
    $document = [System.Text.Json.JsonDocument]::Parse($raw, $options)
    try { Assert-BaselineJsonKeys $document.RootElement } finally { $document.Dispose() }
    $value = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 64 -DateKind String
    if ($Schema) { Assert-BaselineShape $value $Schema }
    return $value
}

function Get-BaselinePath {
    param([string]$Path, [switch]$MustExist)
    if (-not [IO.Path]::IsPathFullyQualified($Path)) { throw "baseline_absolute_path_required: $Path" }
    $full = [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    if ($full -eq [IO.Path]::GetPathRoot($full).TrimEnd('\','/')) { throw "baseline_filesystem_root_forbidden: $Path" }
    $cursor = $full
    $exists = $false
    while ($cursor) {
        try {
            $attributes = [IO.File]::GetAttributes($cursor)
            if ($cursor -eq $full) { $exists = $true }
            if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw "baseline_reparse_path: $cursor" }
        }
        catch [IO.FileNotFoundException] { }
        catch [IO.DirectoryNotFoundException] { }
        $parent = [IO.Path]::GetDirectoryName($cursor)
        if ($parent -eq $cursor) { break }
        $cursor = $parent
    }
    if ($MustExist -and -not $exists) { throw "baseline_path_missing: $full" }
    return $full
}

function Test-BaselineContains {
    param([string]$Parent, [string]$Child)
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $a = [IO.Path]::GetFullPath($Parent).TrimEnd('\','/')
    $b = [IO.Path]::GetFullPath($Child).TrimEnd('\','/')
    return $b.Equals($a, $comparison) -or $b.StartsWith($a + [IO.Path]::DirectorySeparatorChar, $comparison)
}

function Assert-BaselineSeparate {
    param([string]$First, [string]$Second)
    if ((Test-BaselineContains $First $Second) -or (Test-BaselineContains $Second $First)) {
        throw "baseline_path_overlap: '$First' and '$Second'"
    }
}

function Get-BaselineFile {
    param([string]$Path)
    $full = Get-BaselinePath $Path -MustExist
    $before = [IO.FileInfo]::new($full)
    if ($before.Attributes -band [IO.FileAttributes]::Directory) { throw "baseline_file_required: $full" }
    $length = $before.Length
    $stamp = $before.LastWriteTimeUtc.Ticks
    $stream = [IO.File]::OpenRead($full)
    try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() }
    finally { $stream.Dispose() }
    $after = [IO.FileInfo]::new($full)
    if ($after.Length -ne $length -or $after.LastWriteTimeUtc.Ticks -ne $stamp) { throw "baseline_input_changed_during_read: $full" }
    return @{path=$full; sha256=$hash; length=$length}
}

function Get-BaselineInventory {
    param([string]$Root, [string[]]$Files = @())
    $rootPath = Get-BaselinePath $Root -MustExist
    if (-not (Test-Path -LiteralPath $rootPath -PathType Container)) { throw "baseline_directory_required: $rootPath" }
    $fullInventory = $null -eq $Files -or $Files.Count -eq 0
    $paths = [Collections.Generic.List[string]]::new()
    if ($fullInventory) {
        $pending = [Collections.Generic.Queue[string]]::new()
        $pending.Enqueue($rootPath)
        while ($pending.Count) {
            foreach ($item in Get-ChildItem -LiteralPath $pending.Dequeue() -Force) {
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "baseline_reparse_path: $($item.FullName)" }
                if ($item.PSIsContainer) { $pending.Enqueue($item.FullName) }
                else { $paths.Add([IO.Path]::GetRelativePath($rootPath,$item.FullName).Replace('\','/')) }
            }
        }
    }
    else { foreach ($file in $Files) { $paths.Add($file) } }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $inventory = foreach ($relative in @($paths | Sort-Object -CaseSensitive)) {
        if (-not $seen.Add($relative)) { throw "baseline_duplicate_file: $relative" }
        $absolute = Resolve-VoidAgentContainedPath -Root $rootPath -RelativePath $relative
        $file = Get-BaselineFile $absolute
        @{path=$relative; sha256=$file.sha256; length=$file.length}
    }
    if (@($inventory).Count -eq 0) { throw "baseline_empty_artifact: $rootPath" }
    return @{root=$rootPath; files=@($inventory); fullInventory=$fullInventory; contentId=(Get-BaselineDigest @($inventory))}
}

function Write-BaselineImmutable {
    param([string]$Path, $Value)
    $destination = Get-BaselinePath $Path
    $parent = Split-Path -Parent $destination
    [IO.Directory]::CreateDirectory($parent) | Out-Null
    $text = (ConvertTo-BaselineJson $Value) + "`n"
    if (Test-Path -LiteralPath $destination) {
        if ([IO.File]::ReadAllText($destination) -cne $text) { throw "baseline_immutable_conflict: $destination" }
        return
    }
    $temporary = Join-Path $parent ('.baseline-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($text)
        $stream = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        try { [IO.File]::Move($temporary,$destination) }
        catch {
            if (-not (Test-Path -LiteralPath $destination) -or [IO.File]::ReadAllText($destination) -cne $text) { throw }
        }
    }
    finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

function Write-BaselineState {
    param([string]$Path, $Value)
    Assert-BaselineShape $Value 'state'
    Write-VoidAgentJsonFile -Path (Get-BaselinePath $Path) -Value $Value -Depth 64 | Out-Null
}

function New-BaselineRecord {
    param($Context,[string]$Type,$Payload)
    return @{schemaVersion=1;contractId='void.baseline/1';recordType=$Type;scopeId=$Context.Policy.scopeId;createdAtUtc=[DateTime]::UtcNow.ToString('o');payload=$Payload}
}

function Enter-BaselineLock {
    param([string]$Path,[int]$TimeoutMilliseconds=10000)
    $pathValue = Get-BaselinePath $Path
    [IO.Directory]::CreateDirectory((Split-Path -Parent $pathValue)) | Out-Null
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return [IO.File]::Open($pathValue,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) }
        catch [IO.IOException] {
            if ($timer.ElapsedMilliseconds -ge $TimeoutMilliseconds) { throw "baseline_lock_busy: $pathValue" }
            [Threading.Thread]::Sleep(50)
        }
    }
}

function Get-BaselineContext {
    param([string]$PolicyPath,[string]$LocationsPath)
    $policyFile = Get-BaselinePath $PolicyPath -MustExist
    $locationsFile = Get-BaselinePath $LocationsPath -MustExist
    $policy = Read-BaselineJson $policyFile 'policy'
    $locations = Read-BaselineJson $locationsFile 'locations'
    if (-not $locations.locations.Contains($policy.storeKey)) { throw 'baseline_store_location_missing' }
    $store = Get-BaselinePath $locations.locations[$policy.storeKey]
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($consumer in $policy.consumers) {
        if (-not $ids.Add($consumer.id)) { throw "baseline_duplicate_consumer: $($consumer.id)" }
        $operationIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($operation in $consumer.operations) {
            if (-not $operationIds.Add($operation.id)) { throw "baseline_duplicate_operation: $($operation.id)" }
        }
    }
    $context = @{Policy=$policy;PolicyPath=$policyFile;PolicyRoot=(Split-Path -Parent $policyFile);PolicyHash=(Get-VoidAgentFileHash $policyFile);Locations=$locations.locations;LocationsPath=$locationsFile;LocationsHash=(Get-VoidAgentFileHash $locationsFile);Store=$store}
    foreach ($consumer in $policy.consumers) {
        Get-BaselinePin $context $consumer.inspector | Out-Null
        foreach ($operation in $consumer.operations) {
            Get-BaselinePin $context $operation.handler | Out-Null
            Get-BaselinePin $context $operation.argumentsSchema | Out-Null
        }
    }
    return $context
}

function Initialize-BaselineStore {
    param($Context)
    foreach ($directory in @('snapshots','approvals','activations','workspaces','operations','locks')) {
        $path = Get-BaselinePath (Join-Path $Context.Store $directory)
        [IO.Directory]::CreateDirectory($path) | Out-Null
    }
}

function Get-BaselinePin {
    param($Context,$Pin)
    $absolute = Resolve-VoidAgentContainedPath -Root $Context.PolicyRoot -RelativePath $Pin.path
    $file = Get-BaselineFile $absolute
    if ($file.sha256 -cne $Pin.sha256) { throw "baseline_adapter_changed: $absolute" }
    return $file.path
}

function Assert-BaselineContext {
    param($Context)
    if ((Get-VoidAgentFileHash $Context.PolicyPath) -cne $Context.PolicyHash -or (Get-VoidAgentFileHash $Context.LocationsPath) -cne $Context.LocationsHash) {
        throw 'baseline_policy_or_locations_changed'
    }
    foreach ($consumer in $Context.Policy.consumers) {
        Get-BaselinePin $Context $consumer.inspector | Out-Null
        foreach ($operation in $consumer.operations) {
            Get-BaselinePin $Context $operation.handler | Out-Null
            Get-BaselinePin $Context $operation.argumentsSchema | Out-Null
        }
    }
}

function Invoke-BaselineProcess {
    param([string]$Executable,[string[]]$Arguments,[string]$WorkingDirectory,[int]$TimeoutSeconds=900)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Executable
    $start.WorkingDirectory = $WorkingDirectory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw "baseline_process_start_failed: $Executable" }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            $process.Kill($true)
            $process.WaitForExit()
            throw "baseline_handler_timeout: $Executable"
        }
        return @{exitCode=$process.ExitCode;stdout=$stdout.GetAwaiter().GetResult();stderr=$stderr.GetAwaiter().GetResult()}
    }
    finally { $process.Dispose() }
}

function Get-BaselineFilesystemSource {
    param([string]$Root,[string[]]$ExcludeRoots=@())
    $rootPath = Get-BaselinePath $Root -MustExist
    $files = [Collections.Generic.List[object]]::new()
    $pending = [Collections.Generic.Queue[string]]::new()
    $pending.Enqueue($rootPath)
    while ($pending.Count) {
        foreach ($item in Get-ChildItem -LiteralPath $pending.Dequeue() -Force) {
            $excluded = $false
            foreach ($excludedRoot in $ExcludeRoots) {
                if (Test-BaselineContains $excludedRoot $item.FullName) { $excluded=$true; break }
            }
            if ($excluded) { continue }
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "baseline_reparse_path: $($item.FullName)" }
            if ($item.PSIsContainer) { $pending.Enqueue($item.FullName) }
            else {
                $file = Get-BaselineFile $item.FullName
                $files.Add(@{path=[IO.Path]::GetRelativePath($rootPath,$file.path).Replace('\','/');sha256=$file.sha256})
            }
        }
    }
    return @{head=$null;branch=$null;remoteIdentity=$null;dirty=$false;contentId=(Get-BaselineDigest @($files | Sort-Object -Property path -CaseSensitive))}
}

function Get-BaselineSource {
    param([string]$Root,$Anchor,[string[]]$ExcludeRoots=@())
    $head = Invoke-BaselineProcess 'git' @('--no-optional-locks','-C',$Root,'rev-parse','--show-toplevel') $Root
    if ($head.exitCode -ne 0) {
        if ($null -ne $Anchor) { throw "baseline_repository_required: $Root" }
        return Get-BaselineFilesystemSource $Root $ExcludeRoots
    }
    $repoRoot = Get-BaselinePath $head.stdout.Trim() -MustExist
    if (-not ((Test-BaselineContains $repoRoot $Root) -and (Test-BaselineContains $Root $repoRoot))) {
        if ($null -ne $Anchor) { throw "baseline_workspace_must_be_repository_root: $Root" }
        return Get-BaselineFilesystemSource $Root $ExcludeRoots
    }
    $head = Invoke-BaselineProcess 'git' @('--no-optional-locks','-C',$Root,'rev-parse','HEAD') $Root
    if ($head.exitCode -ne 0) { throw 'baseline_repository_head_missing' }
    $branch = Invoke-BaselineProcess 'git' @('--no-optional-locks','-C',$Root,'branch','--show-current') $Root
    $remote = Invoke-BaselineProcess 'git' @('--no-optional-locks','-C',$Root,'config','--get','remote.origin.url') $Root
    $identity = if ($remote.exitCode -eq 0) { ConvertTo-VoidAgentRemoteIdentity $remote.stdout.Trim() } else { $null }
    $status = Invoke-BaselineProcess 'git' @('--no-optional-locks','-C',$Root,'status','--porcelain=v1','-z','--untracked-files=all') $Root
    if ($status.exitCode -ne 0) { throw 'baseline_repository_status_failed' }
    $dirty = $false
    $statusEntries = $status.stdout.Split([char]0,[StringSplitOptions]::RemoveEmptyEntries)
    for ($index=0; $index -lt $statusEntries.Count; $index++) {
        $entry = $statusEntries[$index]
        if ($entry.Length -lt 4) { throw 'baseline_repository_status_invalid' }
        $relativePaths = @($entry.Substring(3))
        if ($entry.Substring(0,2) -match '[RC]') { $index++; if($index -ge $statusEntries.Count){throw 'baseline_repository_status_invalid'}; $relativePaths += $statusEntries[$index] }
        foreach ($relative in $relativePaths) {
            $absolute = Resolve-VoidAgentContainedPath -Root $Root -RelativePath $relative
            $excluded = $false
            foreach ($excludedRoot in $ExcludeRoots) { if(Test-BaselineContains $excludedRoot $absolute){$excluded=$true;break} }
            if (-not $excluded) { $dirty=$true }
        }
    }
    # The root index intentionally ignores product directories. Bind each
    # declared checkout independently so its edits cannot hide behind an
    # unchanged integration commit or an empty root status.
    $members = @()
    if (Test-Path -LiteralPath (Join-Path $Root 'workplace.json')) {
        Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Scope Local
        $layout = Resolve-VoidAgentGovernanceLayout -Root $Root -Type Workspace
        $composition = Read-BaselineJson (Join-Path $Root 'composition.json')
        if ($layout.members.Count -ne $composition.sources.Count) { throw 'baseline_workspace_member_missing' }
        foreach ($declared in $composition.sources) {
            $path = Join-Path $Root $declared.folder
            if ($path -cnotin $layout.members.root) { throw 'baseline_workspace_member_mismatch' }
            $observed = Get-BaselineSource $path $null $ExcludeRoots
            if ($observed.dirty -or $observed.head -cne $declared.commit) { $dirty = $true }
            $members += @{ id=$declared.id; head=$observed.head; remoteIdentity=$observed.remoteIdentity; contentId=$observed.contentId }
        }
    }
    if ($null -ne $Anchor) {
        if ($Anchor.remoteIdentity -and $identity -cne $Anchor.remoteIdentity) { throw 'baseline_repository_identity_mismatch' }
        $ancestry = Invoke-BaselineProcess 'git' @('--no-optional-locks','-C',$Root,'merge-base','--is-ancestor',$Anchor.commit,$head.stdout.Trim()) $Root
        if ($ancestry.exitCode -ne 0) { throw 'baseline_source_anchor_mismatch' }
        if (-not $Anchor.allowDirty -and $dirty) { throw 'baseline_dirty_source_forbidden' }
    }
    $listing = Invoke-BaselineProcess 'git' @('--no-optional-locks','-C',$Root,'ls-files','-z','--cached','--others','--exclude-standard') $Root
    if ($listing.exitCode -ne 0) { throw 'baseline_source_inventory_failed' }
    $files = foreach ($relative in @($listing.stdout.Split([char]0,[StringSplitOptions]::RemoveEmptyEntries) | Sort-Object -Unique -CaseSensitive)) {
        $absolute = Resolve-VoidAgentContainedPath -Root $Root -RelativePath $relative
        $excluded = $false
        foreach ($excludedRoot in $ExcludeRoots) { if (Test-BaselineContains $excludedRoot $absolute) { $excluded=$true; break } }
        if ($excluded) { continue }
        if (Test-Path -LiteralPath $absolute -PathType Leaf) { $entry=Get-BaselineFile $absolute; @{path=$relative;sha256=$entry.sha256} }
        else { @{path=$relative;sha256=$null} }
    }
    $contentId = Get-BaselineDigest @($files)
    if ($members.Count) { $contentId = Get-BaselineDigest @{ root=$contentId; members=$members } }
    return @{head=$head.stdout.Trim();branch=$branch.stdout.Trim();remoteIdentity=$identity;dirty=$dirty;contentId=$contentId}
}

function Assert-BaselineDurablePath {
    param($Context,[string]$Path)
    # A throwaway fixture may keep its entire authority under the same disposable root.
    $cursor = [IO.Path]::GetFullPath($Path)
    while ($cursor) {
        if ([IO.Path]::GetFileName($cursor) -eq '.local' -and !(Test-BaselineContains $cursor $Context.Store)) {
            throw "baseline_disposable_input: $Path"
        }
        $cursor = [IO.Path]::GetDirectoryName($cursor)
    }
}

function Get-BaselinePinnedFile {
    param($Context,$Pin)
    # Relocate a particular immutable reference without rewriting its snapshot or approval.
    # A missing or corrupt mapped file must fail verification even if the original still exists.
    $bytes = [Text.Encoding]::UTF8.GetBytes($Pin.path + [char]0 + $Pin.sha256)
    $key = 'pinned-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    if ($Context.Locations.Contains($key)) {
        Assert-BaselineDurablePath $Context $Context.Locations[$key]
        return Get-BaselineFile $Context.Locations[$key]
    }
    return Get-BaselineFile $Pin.path
}

function Get-BaselineSnapshot {
    param($Context,[string]$SnapshotId,[switch]$Verify)
    if ($SnapshotId -cnotmatch '^[0-9a-f]{64}$') { throw 'baseline_snapshot_id_invalid' }
    $path = Join-Path $Context.Store ('snapshots/' + $SnapshotId + '.json')
    $snapshot = Read-BaselineJson (Get-BaselinePath $path -MustExist) 'snapshot'
    $identity = @{} + $snapshot
    $identity.Remove('snapshotId')
    if ((Get-BaselineDigest $identity) -cne $SnapshotId -or $snapshot.snapshotId -cne $SnapshotId -or $snapshot.scopeId -cne $Context.Policy.scopeId) { throw 'baseline_snapshot_identity_mismatch' }
    if ($snapshot.policyHash -cne $Context.PolicyHash) { throw 'baseline_snapshot_policy_mismatch' }
    if ($Verify) {
        $artifactIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($artifact in $snapshot.artifacts) {
            if (-not $artifactIds.Add($artifact.id)) { throw 'baseline_duplicate_artifact' }
            if (-not $Context.Locations.Contains($artifact.locationKey)) { throw "baseline_artifact_location_missing: $($artifact.id)" }
            $root = Get-BaselinePath $Context.Locations[$artifact.locationKey] -MustExist
            Assert-BaselineSeparate $Context.Store $root
            $paths = if ($artifact.fullInventory) { @() } else { @($artifact.files | ForEach-Object { $_.path }) }
            $inventory = Get-BaselineInventory $root $paths
            if ($inventory.contentId -cne $artifact.contentId -or (Get-BaselineDigest $inventory.files) -cne (Get-BaselineDigest $artifact.files)) { throw "baseline_artifact_changed: $($artifact.id)" }
        }
        foreach ($consumer in $Context.Policy.consumers) {
            foreach ($id in $consumer.artifactIds) { if (-not $artifactIds.Contains($id)) { throw "baseline_required_artifact_missing: $id" } }
        }
        foreach ($evidence in $snapshot.evidence) {
            if ((Get-BaselinePinnedFile $Context $evidence).sha256 -cne $evidence.sha256) { throw "baseline_evidence_changed: $($evidence.id)" }
        }
    }
    return $snapshot
}

function Get-BaselineSelector {
    param($Context,[switch]$Probe)
    $path = Join-Path $Context.Store 'current.json'
    if (-not (Test-Path -LiteralPath $path)) {
        if ($Context['BarrierId'] -or $Probe) { throw 'baseline_not_active' }
        return $null
    }
    $record = Read-BaselineJson (Get-BaselinePath $path -MustExist)
    $guard = $null
    if ($record.contractId -ceq 'void.baseline-admission/1') {
        # A closed selector never contains an activation payload. Earlier readers
        # reject its contract before dispatch, even after a host restart.
        if ($record.Count -ne 3 -or $record.schemaVersion -ne 1 -or $record.leaseSha256 -cnotmatch '\A[0-9a-f]{64}\z') { throw 'baseline_barrier_selector_invalid' }
        $leasePath = Join-Path $Context.Store ('admission/' + $record.leaseSha256 + '.json')
        $guard = Read-BaselineJson (Get-BaselinePath $leasePath -MustExist)
        if ($guard.Count -ne 6 -or $guard.contractId -cne 'void.baseline-admission/1' -or
            $guard.scopeId -cne $Context.Policy.scopeId -or $guard.policyHash -cne $Context.PolicyHash -or
            $guard.activationSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or $guard.ownerSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
            $guard.registrationHash -cnotmatch '\A[0-9a-f]{64}\z' -or (Get-BaselineDigest $guard) -cne $record.leaseSha256) { throw 'baseline_barrier_lease_invalid' }
        if ($Context['BarrierId']) {
            if ((Get-BaselineDigest $Context.BarrierId) -cne $guard.ownerSha256) { throw 'baseline_barrier_owner_mismatch' }
        }
        elseif (-not $Probe) { throw 'baseline_barrier_closed' }
        $historyPath = Join-Path $Context.Store ('activations/' + $guard.activationSha256 + '.json')
        $record = Read-BaselineJson (Get-BaselinePath $historyPath -MustExist) 'state'
        if ((Get-BaselineDigest $record) -cne $guard.activationSha256 -or $record.payload.policyHash -cne $Context.PolicyHash) { throw 'baseline_barrier_activation_changed' }
    }
    else {
        Assert-BaselineShape $record 'state'
        $historyPath = Join-Path $Context.Store ('activations/' + (Get-BaselineDigest $record) + '.json')
        $history = Read-BaselineJson (Get-BaselinePath $historyPath -MustExist) 'state'
        if ((Get-BaselineDigest $history) -cne (Get-BaselineDigest $record)) { throw 'baseline_activation_history_mismatch' }
    }
    if ($record.recordType -cne 'activation' -or $record.scopeId -cne $Context.Policy.scopeId) { throw 'baseline_current_record_invalid' }
    return @{record=$record;guard=$guard}
}

function Get-BaselineCurrent {
    param($Context)
    $selector = Get-BaselineSelector $Context
    if ($null -eq $selector) { return $null }
    if ($Context['BarrierId'] -and -not $selector.guard) { throw 'baseline_barrier_required' }
    return $selector.record.payload
}

function New-VoidAgentBaselineSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[Parameter(Mandatory)][string]$CandidatePath)
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $candidate = Read-BaselineJson (Get-BaselinePath $CandidatePath -MustExist) 'candidate'
    if ($candidate.scopeId -cne $context.Policy.scopeId) { throw 'baseline_scope_mismatch' }
    $artifacts = foreach ($item in $candidate.artifacts) {
        if (-not $context.Locations.Contains($item.locationKey)) { throw "baseline_artifact_location_missing: $($item.id)" }
        $root = Get-BaselinePath $context.Locations[$item.locationKey] -MustExist
        Assert-BaselineDurablePath $context $root
        Assert-BaselineSeparate $context.Store $root
        $inventory = Get-BaselineInventory $root @($item.files)
        $source = $item.source
        if ($source.Contains('locationKey')) {
            if (-not $context.Locations.Contains($source.locationKey)) { throw 'baseline_source_location_missing' }
            Assert-BaselineDurablePath $context $context.Locations[$source.locationKey]
            $captured = Get-BaselineSource (Get-BaselinePath $context.Locations[$source.locationKey] -MustExist) $null
            if ($source.commit -and $source.commit -cne $captured.head) { throw 'baseline_producer_commit_mismatch' }
            if ($source.contentId -and $source.contentId -cne $captured.contentId) { throw 'baseline_producer_content_mismatch' }
            $source = @{commit=$captured.head;contentId=$captured.contentId;locationKey=$source.locationKey}
        }
        @{id=$item.id;locationKey=$item.locationKey;fullInventory=$inventory.fullInventory;contentId=$inventory.contentId;files=$inventory.files;dimensions=$item.dimensions;source=$source}
    }
    $evidenceIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $evidence = foreach ($item in $candidate.evidence) {
        if (-not $evidenceIds.Add($item.id)) { throw 'baseline_duplicate_evidence' }
        Assert-BaselineDurablePath $context $item.path
        $file = Get-BaselineFile $item.path
        @{id=$item.id;path=$file.path;sha256=$file.sha256}
    }
    $snapshot = @{schemaVersion=1;contractId='void.baseline/1';scopeId=$candidate.scopeId;policyHash=$context.PolicyHash;description=$candidate.description;artifacts=@($artifacts);evidence=@($evidence)}
    $snapshotId = Get-BaselineDigest $snapshot
    $snapshot.snapshotId = $snapshotId
    Assert-BaselineShape $snapshot 'snapshot'
    Assert-BaselineContext $context
    Initialize-BaselineStore $context
    $path = Join-Path $context.Store ('snapshots/' + $snapshotId + '.json')
    Write-BaselineImmutable $path $snapshot
    Get-BaselineSnapshot $context $snapshotId -Verify | Out-Null
    return @{status='captured';snapshotId=$snapshotId;path=$path;snapshot=$snapshot}
}

function Test-VoidAgentBaselineSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[Parameter(Mandatory)][string]$SnapshotId,[switch]$RequireApproval)
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $snapshot = Get-BaselineSnapshot $context $SnapshotId -Verify
    if ($RequireApproval) {
        Assert-BaselineRequiredEvidence $context $snapshot
        Assert-BaselineApproval $context $SnapshotId | Out-Null
    }
    return @{status='verified';snapshotId=$SnapshotId;scopeId=$context.Policy.scopeId;artifactCount=@($snapshot.artifacts).Count}
}

function Approve-VoidAgentBaseline {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[Parameter(Mandatory)][string]$SnapshotId,[Parameter(Mandatory)][string]$ApprovalReference)
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    Get-BaselinePath $context.Store -MustExist | Out-Null
    $lock = Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock')
    try {
        $snapshot = Get-BaselineSnapshot $context $SnapshotId -Verify
        Assert-BaselineRequiredEvidence $context $snapshot
        Assert-BaselineDurablePath $context $ApprovalReference
        $file = Get-BaselineFile $ApprovalReference
        $path = Join-Path $context.Store ('approvals/' + $SnapshotId + '.json')
        if (Test-Path -LiteralPath $path) {
            $existing = Read-BaselineJson $path 'state'
            if ($existing.recordType -cne 'approval' -or $existing.payload.policyHash -cne $context.PolicyHash -or $existing.payload.reference.sha256 -cne $file.sha256 -or $existing.payload.reference.path -cne $file.path) { throw 'baseline_approval_conflict' }
            return @{status='approved';snapshotId=$SnapshotId;path=$path}
        }
        $record = New-BaselineRecord $context 'approval' @{snapshotId=$SnapshotId;policyHash=$context.PolicyHash;reference=@{path=$file.path;sha256=$file.sha256}}
        Assert-BaselineShape $record 'state'
        Assert-BaselineContext $context
        Write-BaselineImmutable $path $record
        return @{status='approved';snapshotId=$SnapshotId;path=$path}
    }
    finally { $lock.Dispose() }
}

function Assert-BaselineRequiredEvidence {
    param($Context,$Snapshot)
    $evidenceIds = @($Snapshot.evidence | ForEach-Object { $_.id })
    foreach ($id in $Context.Policy.requiredEvidence) {
        if ($evidenceIds -cnotcontains $id) { throw "baseline_required_evidence_missing: $id" }
    }
}

function Assert-BaselineApproval {
    param($Context,[string]$SnapshotId)
    $path = Get-BaselinePath (Join-Path $Context.Store ('approvals/' + $SnapshotId + '.json')) -MustExist
    $record = Read-BaselineJson $path 'state'
    if ($record.recordType -cne 'approval' -or $record.scopeId -cne $Context.Policy.scopeId -or $record.payload.snapshotId -cne $SnapshotId -or $record.payload.policyHash -cne $Context.PolicyHash) { throw 'baseline_approval_invalid' }
    if ((Get-BaselinePinnedFile $Context $record.payload.reference).sha256 -cne $record.payload.reference.sha256) { throw 'baseline_approval_reference_changed' }
    return @{path=$path;sha256=(Get-VoidAgentFileHash $path)}
}

function Set-VoidAgentBaseline {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[Parameter(Mandatory)][string]$SnapshotId,[Parameter(Mandatory)][ValidateRange(0,[long]::MaxValue)][long]$ExpectedGeneration,[Parameter(Mandatory)][string]$Reason,[string]$BarrierId)
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $context.BarrierId = $BarrierId
    Get-BaselinePath $context.Store -MustExist | Out-Null
    $lock = Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock')
    try {
        $selector = Get-BaselineSelector $context
        $current = if ($selector) { $selector.record.payload }
        if ($BarrierId -and -not $selector.guard) { throw 'baseline_barrier_required' }
        $generation = if ($null -eq $current) { 0L } else { [long]$current.generation }
        if ($ExpectedGeneration -ne $generation) { throw "baseline_generation_conflict: expected $ExpectedGeneration, actual $generation" }
        $snapshot = Get-BaselineSnapshot $context $SnapshotId -Verify
        Assert-BaselineRequiredEvidence $context $snapshot
        $approval = Assert-BaselineApproval $context $SnapshotId
        $payload = @{generation=($generation+1);previousGeneration=$generation;snapshotId=$SnapshotId;policyHash=$context.PolicyHash;reason=$Reason;approval=$approval}
        $record = New-BaselineRecord $context 'activation' $payload
        Assert-BaselineShape $record 'state'
        Assert-BaselineContext $context
        Write-BaselineImmutable (Join-Path $context.Store ('activations/' + (Get-BaselineDigest $record) + '.json')) $record
        if ($BarrierId) {
            if ($selector.guard.registrationHash -cne (Get-BaselineRegistrationDigest (Get-BaselineRegisteredWorkspaces $context))) { throw 'baseline_barrier_registration_changed' }
            Write-BaselineGuardedSelector $context $record $selector.guard.registrationHash
        }
        else { Write-BaselineState (Join-Path $context.Store 'current.json') $record }
        return @{status='active';generation=$payload.generation;snapshotId=$SnapshotId;scopeId=$context.Policy.scopeId}
    }
    finally { $lock.Dispose() }
}

function Get-BaselineConsumer {
    param($Context,[string]$ConsumerId)
    $found = @($Context.Policy.consumers | Where-Object { $_.id -ceq $ConsumerId })
    if ($found.Count -ne 1) { throw "baseline_consumer_unknown: $ConsumerId" }
    return $found[0]
}

function Get-BaselineRetirement {
    # A retirement is an immutable record beside the registration it retires, pinned to that registration's bytes.
    param($Context,[string]$WorkspaceId)
    $path = Join-Path $Context.Store ('workspaces/' + $WorkspaceId + '/retirement.json')
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $record = Read-BaselineJson (Get-BaselinePath $path -MustExist) 'state'
    $registration = Get-BaselinePath (Join-Path $Context.Store ('workspaces/' + $WorkspaceId + '/registration.json')) -MustExist
    if ($record.recordType -cne 'retirement' -or $record.scopeId -cne $Context.Policy.scopeId -or $record.payload.workspaceId -cne $WorkspaceId -or
        $record.payload.registrationSha256 -cne (Get-VoidAgentFileHash $registration)) { throw 'baseline_workspace_retirement_invalid' }
    return $record.payload
}

function Get-BaselineWorkspace {
    param($Context,[string]$WorkspaceId,[switch]$AllowRetired)
    if ($WorkspaceId -cnotmatch '^[a-z0-9][a-z0-9._-]{0,95}$') { throw 'baseline_workspace_id_invalid' }
    $path = Join-Path $Context.Store ('workspaces/' + $WorkspaceId + '/registration.json')
    $record = Read-BaselineJson (Get-BaselinePath $path -MustExist) 'state'
    if ($record.recordType -cne 'registration' -or $record.scopeId -cne $Context.Policy.scopeId -or $record.payload.workspace.id -cne $WorkspaceId) { throw 'baseline_workspace_registration_invalid' }
    if (-not $AllowRetired -and $null -ne (Get-BaselineRetirement $Context $WorkspaceId)) { throw "baseline_workspace_retired: $WorkspaceId" }
    if ($record.payload.policyHash -cne $Context.PolicyHash) { throw 'baseline_workspace_policy_changed' }
    return $record.payload.workspace
}

function Test-BaselineRetired {
    param($Context,[string]$WorkspaceId)
    return $null -ne (Get-BaselineRetirement $Context $WorkspaceId)
}

function Get-BaselineSelection {
    param($Context,$Workspace)
    $current = Get-BaselineCurrent $Context
    $generation = if ($null -eq $current) { 0L } else { [long]$current.generation }
    if ($Workspace.purpose -ceq 'current') {
        if ($null -eq $current) { throw 'baseline_not_active' }
        $snapshotId = $current.snapshotId
    }
    else { $snapshotId = $Workspace.snapshotId }
    $snapshot = Get-BaselineSnapshot $Context $snapshotId -Verify
    Assert-BaselineWorkspaceLocations $Context $Workspace $snapshot
    if ($Workspace.purpose -cne 'candidate') { Assert-BaselineApproval $Context $snapshotId | Out-Null }
    $consumer = Get-BaselineConsumer $Context $Workspace.consumerId
    $artifacts = foreach ($id in $consumer.artifactIds) {
        $artifact = @($snapshot.artifacts | Where-Object { $_.id -ceq $id })[0]
        foreach ($key in $Workspace.dimensions.Keys) {
            if ($artifact.dimensions.Contains($key) -and $Workspace.dimensions[$key] -cne $artifact.dimensions[$key]) { throw "baseline_dimension_mismatch: $key" }
        }
        $resolved = @{} + $artifact
        $resolved.root = Get-BaselinePath $Context.Locations[$artifact.locationKey] -MustExist
        $resolved.Remove('locationKey')
        $resolved
    }
    return @{generation=$generation;snapshotId=$snapshotId;scopeId=$Context.Policy.scopeId;artifacts=@($artifacts)}
}

function Assert-BaselineWorkspaceLocations {
    param($Context,$Workspace,$Snapshot)
    Get-BaselinePath $Workspace.root -MustExist | Out-Null
    $projection = if ($Workspace.projectionPath) { Get-BaselinePath (Resolve-VoidAgentContainedPath -Root $Workspace.root -RelativePath $Workspace.projectionPath) } else { $null }
    foreach ($artifact in $Snapshot.artifacts) {
        $artifactRoot = Get-BaselinePath $Context.Locations[$artifact.locationKey] -MustExist
        foreach ($output in $Workspace.outputRoots) { Assert-BaselineSeparate (Get-BaselinePath $output) $artifactRoot }
        if ($projection) { Assert-BaselineSeparate $projection $artifactRoot }
    }
    foreach ($output in $Workspace.outputRoots) {
        Assert-BaselineSeparate (Get-BaselinePath $output) $Context.Store
        if (Test-BaselineContains $output $Workspace.root) { throw 'baseline_output_contains_workspace' }
    }
    if ($projection) { Assert-BaselineSeparate $projection $Context.Store }
}

function Get-BaselineWorkspaceSource {
    param($Workspace,$Consumer)
    $excluded = @(Get-BaselineOwnedOutputRoots $Workspace)
    if ($Workspace.projectionPath) { $excluded += Resolve-VoidAgentContainedPath -Root $Workspace.root -RelativePath $Workspace.projectionPath }
    return Get-BaselineSource $Workspace.root $Consumer.sourceAnchor $excluded
}

function Register-VoidAgentBaselineWorkspace {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[Parameter(Mandatory)][string]$WorkspacePath)
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $workspace = Read-BaselineJson (Get-BaselinePath $WorkspacePath -MustExist) 'workspace'
    $workspace.root = Get-BaselinePath $workspace.root -MustExist
    Assert-BaselineDurablePath $context $workspace.root
    if (-not (Test-Path -LiteralPath $workspace.root -PathType Container)) { throw 'baseline_workspace_directory_required' }
    if (($workspace.purpose -ceq 'current') -ne ($null -eq $workspace.snapshotId)) { throw 'baseline_workspace_snapshot_context_invalid' }
    $consumer = Get-BaselineConsumer $context $workspace.consumerId
    $selection = Get-BaselineSelection $context $workspace
    $workspace.outputRoots = @($workspace.outputRoots | ForEach-Object { Get-BaselinePath $_ })
    foreach ($output in $workspace.outputRoots) {
        if (Test-BaselineContains $output $workspace.root) { throw 'baseline_output_contains_workspace' }
        Assert-BaselineSeparate $output $context.Store
        foreach ($artifact in $selection.artifacts) { Assert-BaselineSeparate $output $artifact.root }
    }
    if ($workspace.projectionPath) {
        $projection = Get-BaselinePath (Resolve-VoidAgentContainedPath -Root $workspace.root -RelativePath $workspace.projectionPath)
        foreach ($artifact in $selection.artifacts) { Assert-BaselineSeparate $projection $artifact.root }
    }
    $source = Get-BaselineWorkspaceSource $workspace $consumer
    $lock = Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock')
    try {
        Get-BaselineCurrent $context | Out-Null
        $path = Join-Path $context.Store ('workspaces/' + $workspace.id + '/registration.json')
        if (Test-Path -LiteralPath $path) {
            $existing = Get-BaselineWorkspace $context $workspace.id
            if ((Get-BaselineDigest $existing) -cne (Get-BaselineDigest $workspace)) { throw 'baseline_workspace_registration_conflict' }
            return @{status='registered';workspaceId=$workspace.id;path=$path}
        }
        foreach ($directory in Get-ChildItem -LiteralPath (Join-Path $context.Store 'workspaces') -Directory) {
            if (Test-BaselineRetired $context $directory.Name) { continue }   # a retired root or output may be registered again under a new ID
            $other = Get-BaselineWorkspace $context $directory.Name
            if ($other.root -eq $workspace.root) { throw 'baseline_workspace_root_already_registered' }
            foreach ($output in $workspace.outputRoots) {
                if (Test-BaselineContains $output $other.root) { throw 'baseline_output_contains_other_workspace' }
                foreach ($otherOutput in $other.outputRoots) { Assert-BaselineSeparate $output $otherOutput }
            }
            foreach ($otherOutput in $other.outputRoots) {
                if (Test-BaselineContains $otherOutput $workspace.root) { throw 'baseline_workspace_inside_other_output' }
            }
        }
        Assert-BaselineContext $context
        $record = New-BaselineRecord $context 'registration' @{workspace=$workspace;source=$source;policyHash=$context.PolicyHash}
        Assert-BaselineShape $record 'state'
        Write-BaselineImmutable $path $record
        return @{status='registered';workspaceId=$workspace.id;path=$path;source=$source}
    }
    finally { $lock.Dispose() }
}

function New-BaselineRequest {
    param($Context,$Workspace,$Selection,[string]$Phase,[string]$OperationId,[string]$Operation,$Arguments,$Before,$Result)
    $source = Get-BaselineWorkspaceSource $Workspace (Get-BaselineConsumer $Context $Workspace.consumerId)
    $definition = @{} + $Workspace
    $definition.Remove('_registeredOutputRoots')
    return @{schemaVersion=1;phase=$Phase;operationId=$OperationId;operationName=$Operation;arguments=$Arguments;workspace=$definition;source=$source;baseline=$Selection;previousObservation=$Before;operationResult=$Result}
}

function Invoke-BaselineAdapter {
    param($Context,$Pin,$Request,[string]$Directory,[string]$Schema)
    $handler = Get-BaselinePin $Context $Pin
    $requestPath = Join-Path $Directory ($Request.phase + '.request.json')
    $responsePath = Join-Path $Directory ($Request.phase + '.response.json')
    Write-BaselineImmutable $requestPath $Request
    if (Test-Path -LiteralPath $responsePath) { throw 'baseline_response_already_exists' }
    $timeout = if ($Pin.Contains('timeoutSeconds')) { [int]$Pin.timeoutSeconds } else { 900 }
    $hostPath = (Get-Process -Id $PID).Path
    $result = Invoke-BaselineProcess $hostPath @('-NoProfile','-NonInteractive','-File',$handler,'-RequestPath',$requestPath,'-ResponsePath',$responsePath) $Request.workspace.root $timeout
    [IO.File]::WriteAllText((Join-Path $Directory ($Request.phase + '.stdout.log')),$result.stdout,[Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $Directory ($Request.phase + '.stderr.log')),$result.stderr,[Text.UTF8Encoding]::new($false))
    Get-BaselinePin $Context $Pin | Out-Null
    if ($result.exitCode -ne 0) { throw "baseline_adapter_exit: $($result.exitCode); $Directory" }
    return Read-BaselineJson (Get-BaselinePath $responsePath -MustExist) $Schema
}

function Get-BaselineEvidence {
    param([string[]]$Paths)
    $references = foreach ($path in @($Paths | Sort-Object -Unique)) {
        $file = Get-BaselineFile $path
        @{path=$file.path;sha256=$file.sha256}
    }
    return ,@($references)
}

function Assert-BaselineObservation {
    param($Context,$Workspace,$Selection,$Observation,[switch]$RequirePass)
    Assert-BaselineShape $Observation 'observation'
    if ($RequirePass -and $Observation.status -cne 'passed') { throw "baseline_observation_$($Observation.status): $($Observation.summary)" }
    if ($Observation.status -cne 'passed') { return }
    if ((Get-BaselineDigest $Workspace.dimensions) -cne (Get-BaselineDigest $Observation.dimensions)) { throw 'baseline_effective_dimensions_mismatch' }
    if ($Observation.inUseSnapshotId -and $Observation.inUseSnapshotId -cne $Selection.snapshotId) { throw 'baseline_in_use_snapshot_mismatch' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($actual in $Observation.artifacts) {
        if (-not $seen.Add($actual.id)) { throw 'baseline_duplicate_effective_artifact' }
        $expected = @($Selection.artifacts | Where-Object { $_.id -ceq $actual.id })
        if ($expected.Count -ne 1) { throw "baseline_unexpected_effective_artifact: $($actual.id)" }
        $paths = if ($expected[0].fullInventory) { @() } else { @($expected[0].files | ForEach-Object { $_.path }) }
        $inventory = Get-BaselineInventory $actual.root $paths
        Assert-BaselineSeparate $Context.Store $inventory.root
        foreach ($output in $Workspace.outputRoots) { Assert-BaselineSeparate $output $inventory.root }
        if ($inventory.contentId -cne $expected[0].contentId -or (Get-BaselineDigest $inventory.files) -cne (Get-BaselineDigest $expected[0].files)) { throw "baseline_effective_artifact_mismatch: $($actual.id)" }
    }
    if ($seen.Count -ne @($Selection.artifacts).Count) { throw 'baseline_effective_artifact_missing' }
    Get-BaselineEvidence @($Observation.evidence) | Out-Null
}

function Get-BaselineCacheKey {
    param($Context,$Workspace,$Selection)
    $artifacts = @($Selection.artifacts | ForEach-Object { @{id=$_.id;contentId=$_.contentId;dimensions=$_.dimensions} })
    return Get-BaselineDigest @{workspaceId=$Workspace.id;root=$Workspace.root;dimensions=$Workspace.dimensions;artifacts=$artifacts;policyHash=$Context.PolicyHash}
}

function Assert-BaselineCache {
    param($Context,$Workspace,$Selection,[switch]$Write)
    $key = Get-BaselineCacheKey $Context $Workspace $Selection
    foreach ($root in $Workspace.outputRoots) {
        $path = Join-Path (Get-BaselinePath $root) '.vaw-baseline-cache.json'
        $stamp = @{contractId='void.baseline/1';workspaceId=$Workspace.id;cacheKey=$key}
        if (Test-Path -LiteralPath $path) {
            $existing = Read-BaselineJson $path
            if ($existing -isnot [Collections.IDictionary] -or @($existing.Keys).Count -ne 3 -or -not $existing.Contains('contractId') -or $existing.contractId -cne 'void.baseline/1' -or -not $existing.Contains('workspaceId') -or $existing.workspaceId -cne $Workspace.id -or -not $existing.Contains('cacheKey')) { throw "baseline_cache_ownership_conflict: $path" }
            if (-not $Write -and $existing.cacheKey -cne $key) { throw "baseline_cache_identity_mismatch: $root" }
        }
        elseif (-not $Write) { throw "baseline_cache_not_adopted: $root" }
        if ($Write) { Write-VoidAgentJsonFile -Path $path -Value $stamp | Out-Null }
    }
}

function Write-BaselineAdoption {
    param($Context,$Workspace,$Selection,$Observation,$Source,[string]$Status)
    Assert-BaselineObservation $Context $Workspace $Selection $Observation -RequirePass
    if ($Workspace.projectionPath) {
        $projection = Get-BaselinePath (Resolve-VoidAgentContainedPath -Root $Workspace.root -RelativePath $Workspace.projectionPath)
        if (Test-Path -LiteralPath $projection) {
            $prior = Read-BaselineJson $projection
            if ($prior -isnot [Collections.IDictionary] -or -not $prior.Contains('contractId') -or $prior.contractId -cne 'void.baseline/1' -or -not $prior.Contains('workspaceId') -or $prior.workspaceId -cne $Workspace.id) { throw 'baseline_projection_ownership_conflict' }
        }
        Write-VoidAgentJsonFile -Path $projection -Value @{schemaVersion=1;contractId='void.baseline/1';workspaceId=$Workspace.id;scopeId=$Context.Policy.scopeId;generation=$Selection.generation;snapshotId=$Selection.snapshotId;artifacts=$Selection.artifacts;dimensions=$Workspace.dimensions} -Depth 64 | Out-Null
    }
    Assert-BaselineCache $Context $Workspace $Selection -Write
    $record = New-BaselineRecord $Context 'adoption' @{workspaceId=$Workspace.id;generation=$Selection.generation;snapshotId=$Selection.snapshotId;status=$Status;summary=$Observation.summary;observation=$Observation;source=$Source;evidence=(Get-BaselineEvidence @($Observation.evidence))}
    $path = Join-Path $Context.Store ('workspaces/' + $Workspace.id + '/adoption.json')
    Write-BaselineState $path $record
    return $path
}

function Enter-BaselineWorkspaceLocks {
    param($Context,$Workspace,[int]$TimeoutMilliseconds=10000)
    $locks = [Collections.Generic.List[IDisposable]]::new()
    try {
        $keys = @('workspace-' + $Workspace.id)
        foreach ($root in (Get-BaselineOwnedOutputRoots $Workspace)) { $keys += 'output-' + (Get-BaselineDigest $root.ToLowerInvariant()) }
        foreach ($key in @($keys | Sort-Object -Unique)) { $locks.Add((Enter-BaselineLock (Join-Path $Context.Store ('locks/' + $key + '.lock')) $TimeoutMilliseconds)) }
        return ,$locks
    }
    catch { foreach ($lock in $locks) { $lock.Dispose() }; throw }
}

function Sync-VoidAgentBaselineWorkspace {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[Parameter(Mandatory)][string]$WorkspaceId,[Nullable[long]]$ExpectedGeneration,[string]$ExpectedSnapshotId,[ValidateRange(0,10000)][int]$LockTimeoutMilliseconds=10000,[string]$BarrierId)
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $context.BarrierId = $BarrierId
    if ($BarrierId -and ($null -eq $ExpectedGeneration -or -not $ExpectedSnapshotId)) { throw 'baseline_barrier_target_required' }
    $workspace = Get-BaselineWorkspace $context $WorkspaceId
    Assert-VoidAgentActivationAllowsWork -Path $workspace.root -RuntimeRoot $script:baselineRuntimeRoot
    $locks = Enter-BaselineWorkspaceLocks $context $workspace $LockTimeoutMilliseconds
    $authorityLock = $null
    try {
        $consumer = Get-BaselineConsumer $context $workspace.consumerId
        $selection = Get-BaselineSelection $context $workspace
        Assert-BaselineTarget $selection $ExpectedGeneration $ExpectedSnapshotId
        $workspace = Resolve-BaselineExecutionWorkspace $context $workspace $selection
        $source = Get-BaselineWorkspaceSource $workspace $consumer
        $operationId = 'sync-' + [Guid]::NewGuid().ToString('N')
        $directory = Join-Path $context.Store ('operations/' + $operationId)
        $request = New-BaselineRequest $context $workspace $selection 'inspect-before' $operationId 'sync' @{} $null $null
        $observation = Invoke-BaselineAdapter $context $consumer.inspector $request $directory 'observation'
        Assert-BaselineObservation $context $workspace $selection $observation -RequirePass
        Assert-BaselineContext $context
        $after = Get-BaselineWorkspaceSource $workspace $consumer
        if ((Get-BaselineDigest $source) -cne (Get-BaselineDigest $after)) { throw 'baseline_source_changed_during_inspection' }
        $authorityLock = Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock')
        $current = Get-BaselineCurrent $context
        if ($workspace.purpose -ceq 'current' -and [long]$current.generation -ne $selection.generation) { throw 'baseline_generation_changed_during_sync' }
        $status = $workspace.purpose
        $path = Write-BaselineAdoption $context $workspace $selection $observation $after $status
        return @{status=$status;workspaceId=$WorkspaceId;generation=$selection.generation;snapshotId=$selection.snapshotId;path=$path;observation=$observation}
    }
    finally {
        if ($null -ne $authorityLock) { $authorityLock.Dispose() }
        foreach ($lock in $locks) { $lock.Dispose() }
    }
}

function Invoke-VoidAgentBaselineOperation {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[Parameter(Mandatory)][string]$WorkspaceId,[Parameter(Mandatory)][string]$Operation,[string]$ArgumentsPath,[Nullable[long]]$ExpectedGeneration,[string]$ExpectedSnapshotId,[ValidateRange(0,10000)][int]$LockTimeoutMilliseconds=10000,[string]$BarrierId)
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $context.BarrierId = $BarrierId
    $workspace = Get-BaselineWorkspace $context $WorkspaceId
    Assert-VoidAgentActivationAllowsWork -Path $workspace.root -RuntimeRoot $script:baselineRuntimeRoot
    $consumer = Get-BaselineConsumer $context $workspace.consumerId
    $operations = @($consumer.operations | Where-Object { $_.id -ceq $Operation })
    if ($operations.Count -ne 1) { throw "baseline_operation_unknown: $Operation" }
    $operationDefinition = $operations[0]
    if ($BarrierId -and ($null -eq $ExpectedGeneration -or -not $ExpectedSnapshotId -or $operationDefinition.kind -ceq 'publish')) { throw 'baseline_barrier_operation_forbidden' }
    $arguments = if ($ArgumentsPath) { Read-BaselineJson (Get-BaselinePath $ArgumentsPath -MustExist) } else { @{} }
    if ($arguments -isnot [Collections.IDictionary]) { throw 'baseline_arguments_object_required' }
    $argumentsSchema = Get-BaselinePin $context $operationDefinition.argumentsSchema
    if (-not ((ConvertTo-BaselineJson $arguments) | Test-Json -SchemaFile $argumentsSchema -ErrorAction Stop)) { throw 'baseline_arguments_invalid' }
    $locks = Enter-BaselineWorkspaceLocks $context $workspace $LockTimeoutMilliseconds
    $authorityLock = $null
    $record = $null
    $directory = $null
    try {
        if ($operationDefinition.kind -ceq 'publish') {
            if ($workspace.purpose -cne 'current') { throw 'baseline_publish_requires_current_context' }
            $authorityLock = Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock')
        }
        $selection = Get-BaselineSelection $context $workspace
        Assert-BaselineTarget $selection $ExpectedGeneration $ExpectedSnapshotId
        $workspace = Resolve-BaselineExecutionWorkspace $context $workspace $selection
        $source = Get-BaselineWorkspaceSource $workspace $consumer
        $operationId = 'op-' + [Guid]::NewGuid().ToString('N')
        $directory = Join-Path $context.Store ('operations/' + $operationId)
        [IO.Directory]::CreateDirectory($directory) | Out-Null
        $payload = @{operationId=$operationId;workspaceId=$WorkspaceId;operation=$Operation;generation=$selection.generation;snapshotId=$selection.snapshotId;policyHash=$context.PolicyHash;status='blocked';summary='Operation admission in progress.';sourceBefore=$source;sourceAfter=$null;observationBefore=$null;observationAfter=$null;result=$null;evidence=@();outputs=@()}
        $record = New-BaselineRecord $context 'operation' $payload
        Write-BaselineState (Join-Path $directory 'receipt.json') $record
        $request = New-BaselineRequest $context $workspace $selection 'inspect-before' $operationId $Operation $arguments $null $null
        $before = Invoke-BaselineAdapter $context $consumer.inspector $request $directory 'observation'
        $payload.observationBefore = $before
        if ($operationDefinition.kind -ceq 'prepare' -and $before.status -ceq 'failed') { throw "baseline_observation_failed: $($before.summary)" }
        Assert-BaselineObservation $context $workspace $selection $before -RequirePass:($operationDefinition.kind -cne 'prepare')
        if ($operationDefinition.kind -cne 'prepare') { Assert-BaselineCache $context $workspace $selection }
        Assert-BaselineContext $context
        if ($workspace.purpose -ceq 'current' -and (Get-BaselineCurrent $context).generation -ne $selection.generation) { throw 'baseline_generation_changed_before_dispatch' }
        if ((Get-BaselineDigest $source) -cne (Get-BaselineDigest (Get-BaselineWorkspaceSource $workspace $consumer))) { throw 'baseline_source_changed_before_dispatch' }
        $request = New-BaselineRequest $context $workspace $selection 'run' $operationId $Operation $arguments $before $null
        $result = Invoke-BaselineAdapter $context $operationDefinition.handler $request $directory 'operation-result'
        $payload.result = $result
        if ($result.status -cne 'passed') { throw "baseline_handler_$($result.status): $($result.summary)" }
        $outputs = foreach ($path in $result.outputs) {
            $file = Get-BaselineFile $path
            $owned = $false
            foreach ($root in $workspace.outputRoots) { if (Test-BaselineContains $root $file.path) { $owned=$true; break } }
            if (-not $owned) { throw "baseline_output_not_owned: $path" }
            $file
        }
        $payload.outputs = @($outputs)
        $request = New-BaselineRequest $context $workspace $selection 'inspect-after' $operationId $Operation $arguments $before $result
        $after = Invoke-BaselineAdapter $context $consumer.inspector $request $directory 'observation'
        $payload.observationAfter = $after
        Assert-BaselineObservation $context $workspace $selection $after -RequirePass
        Get-BaselineSnapshot $context $selection.snapshotId -Verify | Out-Null
        Assert-BaselineContext $context
        $payload.sourceAfter = Get-BaselineWorkspaceSource $workspace $consumer
        if ((Get-BaselineDigest $payload.sourceBefore) -cne (Get-BaselineDigest $payload.sourceAfter)) { throw 'baseline_source_changed_during_operation' }
        $payload.evidence = Get-BaselineEvidence @(@($before.evidence) + @($result.evidence) + @($after.evidence))
        if ($null -eq $authorityLock) { $authorityLock = Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock') }
        $current = Get-BaselineCurrent $context
        $status = if ($workspace.purpose -ceq 'current' -and $current.generation -ne $selection.generation) { 'superseded' } else { 'passed' }
        $payload.status = $status
        $payload.summary = if ($status -ceq 'superseded') { 'Completed against the pinned earlier generation; current acceptance is not granted.' } else { $result.summary }
        if ($status -ceq 'passed') {
            $adoptionStatus = $workspace.purpose
            Write-BaselineAdoption $context $workspace $selection $after $payload.sourceAfter $adoptionStatus | Out-Null
        }
        Write-BaselineState (Join-Path $directory 'receipt.json') $record
        return @{status=$status;operationId=$operationId;workspaceId=$WorkspaceId;generation=$selection.generation;snapshotId=$selection.snapshotId;receipt=(Join-Path $directory 'receipt.json');summary=$payload.summary;result=$result}
    }
    catch {
        if ($null -ne $record) {
            $_.Exception.Data['BaselineReceiptPath'] = Join-Path $directory 'receipt.json'
            $record.payload.status = 'failed'
            $record.payload.summary = $_.Exception.Message
            Write-BaselineState (Join-Path $directory 'receipt.json') $record
        }
        throw
    }
    finally {
        if ($null -ne $authorityLock) { $authorityLock.Dispose() }
        foreach ($lock in $locks) { $lock.Dispose() }
    }
}

function Disable-VoidAgentBaselineWorkspace {
    # Retires a registration: it stays as written (registrations are immutable) and an immutable retirement record
    # beside it removes it from status, sync, invoke, propagation and registration conflicts. The root need not exist.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[Parameter(Mandatory)][string]$WorkspaceId,[Parameter(Mandatory)][string]$Reason)
    if ([string]::IsNullOrWhiteSpace($Reason)) { throw 'baseline_argument_required: Reason' }
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    Assert-VoidAgentActivationAllowsWork -Path $context.Store -RuntimeRoot $script:baselineRuntimeRoot
    $lock = Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock')
    try {
        Get-BaselineCurrent $context | Out-Null
        $workspace = Get-BaselineWorkspace $context $WorkspaceId -AllowRetired
        $existing = Get-BaselineRetirement $context $WorkspaceId
        if ($null -ne $existing) { return @{status='retired';workspaceId=$WorkspaceId;reason=$existing.reason;alreadyRetired=$true} }
        $registration = Get-BaselinePath (Join-Path $context.Store ('workspaces/' + $WorkspaceId + '/registration.json')) -MustExist
        Assert-BaselineContext $context
        $record = New-BaselineRecord $context 'retirement' @{workspaceId=$WorkspaceId;registrationSha256=(Get-VoidAgentFileHash $registration);reason=$Reason}
        Assert-BaselineShape $record 'state'
        $path = Join-Path $context.Store ('workspaces/' + $WorkspaceId + '/retirement.json')
        Write-BaselineImmutable $path $record
        return @{status='retired';workspaceId=$WorkspaceId;consumerId=$workspace.consumerId;root=$workspace.root;reason=$Reason;path=$path;alreadyRetired=$false}
    }
    finally { $lock.Dispose() }
}

function Get-VoidAgentBaseline {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PolicyPath,[Parameter(Mandatory)][string]$LocationsPath,[string]$BarrierId)
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $context.BarrierId = $BarrierId
    $selector = Get-BaselineSelector $context
    $current = if ($selector) { $selector.record.payload }
    $generation = if ($null -eq $current) { 0L } else { [long]$current.generation }
    $snapshotId = if ($null -eq $current) { $null } else { $current.snapshotId }
    $states = @()
    $workspaceRoot = Join-Path $context.Store 'workspaces'
    if (Test-Path -LiteralPath $workspaceRoot) {
        $states = @(foreach ($directory in Get-ChildItem -LiteralPath $workspaceRoot -Directory) {
            $retirement = Get-BaselineRetirement $context $directory.Name
            if ($null -ne $retirement) {
                $workspace = Get-BaselineWorkspace $context $directory.Name -AllowRetired
                @{workspaceId=$workspace.id;consumerId=$workspace.consumerId;root=$workspace.root;purpose=$workspace.purpose;status='retired';retirementReason=$retirement.reason;adoptedGeneration=$null;inUseSnapshotId=$null}
                continue
            }
            $workspace = Get-BaselineWorkspace $context $directory.Name
            $path = Join-Path $directory.FullName 'adoption.json'
            $adoption = if (Test-Path -LiteralPath $path) { (Read-BaselineJson $path 'state').payload } else { $null }
            $status = if ($null -eq $adoption) { 'pending' } elseif ($workspace.purpose -cne 'current') { $workspace.purpose } elseif ($adoption.generation -ne $generation -or $adoption.snapshotId -cne $snapshotId) { 'stale' } else { $adoption.status }
            @{workspaceId=$workspace.id;consumerId=$workspace.consumerId;root=$workspace.root;purpose=$workspace.purpose;status=$status;adoptedGeneration=$(if($adoption){$adoption.generation}else{$null});inUseSnapshotId=$(if($adoption){$adoption.observation.inUseSnapshotId}else{$null})}
        })
    }
    $consumers = foreach ($consumer in $context.Policy.consumers) {
        $workspaces = @($states | Where-Object { $_.consumerId -ceq $consumer.id -and $_.purpose -ceq 'current' -and $_.status -cne 'retired' })
        $adopted = $workspaces.Count -gt 0 -and @($workspaces | Where-Object { $_.status -cne 'current' }).Count -eq 0
        @{consumerId=$consumer.id;required=$consumer.required;status=$(if($adopted){'adopted'}else{'pending'});workspaceCount=$workspaces.Count}
    }
    $fullyAdopted = $null -ne $current -and @($consumers | Where-Object { $_.required -and $_.status -cne 'adopted' }).Count -eq 0
    $coordination = Get-BaselinePropagationStatus $context $generation $snapshotId
    if ($null -ne $coordination -and $coordination.status -cne 'completed') { $fullyAdopted = $false }
    return @{status=$(if($null -eq $current){'uninitialized'}elseif($current.policyHash -cne $context.PolicyHash){'policy-changed'}else{'active'});scopeId=$context.Policy.scopeId;generation=$generation;snapshotId=$snapshotId;propagation=$(if($fullyAdopted){'fully-adopted'}else{'pending'});coordination=$coordination;consumers=@($consumers);workspaces=$states;freshness='Recorded adoption only; sync or invoke rechecks effective inputs.'}
}

. (Join-Path $PSScriptRoot 'Propagation.ps1')
. (Join-Path $PSScriptRoot 'Admission.ps1')

Export-ModuleMember -Function @(
    'Get-VoidAgentBaselineBarrier', 'Set-VoidAgentBaselineBarrier',
    'New-VoidAgentBaselineSnapshot', 'Test-VoidAgentBaselineSnapshot',
    'Approve-VoidAgentBaseline', 'Set-VoidAgentBaseline', 'Get-VoidAgentBaseline',
    'Register-VoidAgentBaselineWorkspace', 'Sync-VoidAgentBaselineWorkspace', 'Disable-VoidAgentBaselineWorkspace',
    'Invoke-VoidAgentBaselineOperation', 'Invoke-VoidAgentBaselinePropagation'
)
