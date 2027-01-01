#Requires -Version 7.3
. "$PSScriptRoot/Resolve-Instance.ps1"
. "$PSScriptRoot/PrivateStorage.ps1"
. "$PSScriptRoot/../../scripts/bridge-maintenance.ps1"

function Assert-VawWorkspaceDocumentPack {
    param([Parameter(Mandatory)]$Definition)
    $ErrorActionPreference = 'Stop'
    $roster = $Definition.workspaceDocuments
    $owner = $roster[0]
    $root = $owner.root
    # Use the trusted reader, never the consumer's copy of Bootstrap.ps1.
    # This verifies the committed tree, bootstrap, archive, source pins,
    # tracking manifest and all independent Git origins without acquisition.
    $view = & "$PSScriptRoot/../../scripts/workspace-composition.ps1" -Root $root -Action inspect -Mode qualified
    # The composition reader validates the full pack. Its manifest identifies
    # shared documentation independently of the optional root license.
    if ($view.State -cne 'inspected' -or @($view.Files.Keys -cmatch '^(Docs|docs)/tracking\.json\z').Count -ne 1 -or
        $view.Members.Count + 1 -ne $roster.Count) {
        throw 'Expected a complete workspace-root documentation pack and all registered members.'
    }
    $workplace = Join-Path $root ".governance/workplaces/$($owner.id)/workplace.json"
    if ((Get-FileHash -LiteralPath $workplace).Hash -ine $view.Files['workplace.json']) {
        throw 'The active workplace projection differs from the selected root.'
    }
    foreach ($member in $view.Members) {
        $match = @($roster | Where-Object { $_.id -ceq $member.Id -and $_.root -ieq $member.Root })
        if ($match.Count -ne 1) { throw 'The registered member roots do not match the composition.' }
    }
}

function Invoke-VawInstance {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('create','check','update','repair','backup','restore','recover','delete','recreate','index','find','blocks','read-block','artifact')][string]$Action,
        [Parameter(Mandatory)][string]$InstallationId,
        [string]$RuntimeRoot = [IO.Path]::GetFullPath("$PSScriptRoot/../.."),
        [string]$Backup, [string]$Confirmation, [switch]$Preview, [string]$Review, [string]$Query,
        $Lease, [guid]$InterruptedOperation, [string]$ProjectRoot, $ArtifactEvent,
        [string]$Scope, [string]$RecordId, [switch]$Full, [switch]$EnrollWorkspace, [switch]$EnrollProject
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $cli = Join-Path $PSScriptRoot '../../apps/Vaw.Instances/bin/cli/Vaw.Instances.exe'
    if (!(Test-Path -LiteralPath $cli -PathType Leaf)) { throw 'Build the instance tool with tools/databases/Build.ps1 first.' }
    $selection = @{RuntimeRoot=$RuntimeRoot; InstallationId=$InstallationId}
    if ($Action -eq 'artifact') {
        if (!$ProjectRoot -or $null -eq $ArtifactEvent -or $Preview -or $Lease) { throw 'Missing or invalid artifact arguments.' }
        $selection.ProjectRoot = $ProjectRoot
    }
    $plan = Resolve-VawDatabasePlan @selection
    $runtime = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($RuntimeRoot))
    # An inspection host may read the inventory, but it must never open the
    # selected generation's databases, even with a caller-supplied lease.
    Assert-VawWritableGeneration $runtime -RestrictOnly
    $lock = Join-Path $runtime 'mcp/bridge.lock'
    $pause = Join-Path $runtime 'installations/bridge.pause'
    $online = $Action -in 'index','find','blocks','read-block','artifact'
    if ($EnrollWorkspace -and ($Action -ne 'index' -or $Full -or !$plan.definition.Contains('workspaceDocuments'))) {
        throw 'Enrollment requires an initial workspace index with no legacy bindings.'
    }
    if ($EnrollProject -and ($Action -ne 'index' -or $Full -or !$plan.definition.Contains('projectDocuments'))) {
        throw 'Enrollment requires an initial standalone project index with no legacy bindings.'
    }
    $operation = [guid]::NewGuid()
    $interrupted = $PSBoundParameters.ContainsKey('InterruptedOperation')
    if ($interrupted) {
        if ($Action -ne 'recover' -or $Lease -or $InterruptedOperation -eq [guid]::Empty -or
            [IO.File]::ReadAllText($pause) -cne $InterruptedOperation.ToString() -or
            (Test-Path -LiteralPath "$runtime/recovery/bridge-$InterruptedOperation")) {
            throw 'Use the matching pause for an interrupted instance swap only.'
        }
        $operation = $InterruptedOperation
    }
    $complete = $false
    $reader = $null
    $ownsLease = $false
    try {
        if ($null -ne $Lease) {
            if ($Lease.Stream -isnot [IO.FileStream] -or !$Lease.Stream.CanWrite -or $Lease.Stream.Name -ne $lock -or
                $Lease.Pause -ne $pause -or [IO.File]::ReadAllText($pause) -cne $Lease.Operation.ToString()) {
                throw 'Expected the active offline migration lease.'
            }
        } elseif ($online) {
            if (!(Test-Path -LiteralPath $lock -PathType Leaf) -or [IO.FileInfo]::new($lock).LinkTarget -or
                [IO.DirectoryInfo]::new("$runtime/mcp").LinkTarget) { throw 'Missing or linked runtime lock.' }
            $reader = [IO.File]::Open($lock,'Open','Read','Read')
            if (Test-Path -LiteralPath $pause) { throw 'Maintenance in progress.' }
        } else {
            $Lease = Enter-VawBridgeMaintenance -RuntimeRoot $runtime -Operation $operation -IfIdle
            $ownsLease = $true
        }
        $fresh = Resolve-VawDatabasePlan @selection
        Assert-VawWritableGeneration $runtime -RestrictOnly
        if (($plan | ConvertTo-Json -Compress -Depth 10) -cne ($fresh | ConvertTo-Json -Compress -Depth 10)) {
            throw 'Registration changed while acquiring the maintenance lock.'
        }
        if (!$Preview -and $Action -notin 'check','find','blocks','read-block') {
            Confirm-VawPrivateStorage -Parent ([IO.Path]::GetDirectoryName($plan.directory))
        }
        foreach ($warning in $plan.warnings) { Write-Warning $warning }
        $plan.definition.routes = $plan.routes
        $request = [ordered]@{action=$Action; directory=$plan.directory; definition=$plan.definition; preview=$Preview.IsPresent}
        if ($Review -and $plan.definition.Contains('workspaceDocuments')) {
            Assert-VawWorkspaceDocumentPack $plan.definition
            if ($EnrollWorkspace) { $request.enrollWorkspace = $true }
        }
        if ($EnrollProject) { $request.enrollProject = $true }
        if ($Full) { $request.full = $true }
        if ($Action -eq 'artifact') {
            $main = Join-Path $plan.directory 'main.sqlite'
            if (![IO.File]::Exists($main)) { throw 'Artifact history requires an existing local instance.' }
            foreach ($file in $main, "$main-wal", "$main-shm", "$main-journal") {
                if ([IO.File]::Exists($file) -and (Get-Item -LiteralPath $file -Force).LinkType) {
                    throw 'Linked artifact database or sidecar.'
                }
            }
            $request.project = $plan.project
            $request.artifact = $ArtifactEvent
        }
        foreach ($name in 'Backup','Confirmation','Review','Query','Scope','RecordId') {
            if ($PSBoundParameters.ContainsKey($name)) {
                $value = $PSBoundParameters[$name]
                if ([string]::IsNullOrWhiteSpace($value)) { throw "Missing $name." }
                if ($name -in 'Backup','Review') { $value = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($value) }
                $request[$name.Substring(0,1).ToLowerInvariant() + $name.Substring(1)] = $value
            }
        }
        if ($Action -eq 'backup') { Confirm-VawPrivateBackup $request.backup }
        $answer = $request | ConvertTo-Json -Depth 12 -Compress | & $cli
        if ($LASTEXITCODE -or !$answer) { throw "Instance operation '$Action' failed for '$InstallationId'." }
        $result = $answer | ConvertFrom-Json -Depth 40
        $complete = $true
        $result
    } finally {
        if ($reader) { $reader.Dispose() }
        if ($ownsLease) {
            if ($interrupted -and !$complete) { $Lease.Stream.Dispose() }
            else { Exit-VawBridgeMaintenance -Lease $Lease -Operation $operation }
        }
    }
}
