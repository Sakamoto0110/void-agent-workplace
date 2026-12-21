#Requires -Version 7.3
. "$PSScriptRoot/Resolve-Instance.ps1"
. "$PSScriptRoot/PrivateStorage.ps1"
. "$PSScriptRoot/../../scripts/bridge-maintenance.ps1"

function Invoke-VawInstance {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('create','check','update','repair','backup','restore','recover','delete','recreate','index','find')][string]$Action,
        [Parameter(Mandatory)][string]$InstallationId,
        [string]$RuntimeRoot = [IO.Path]::GetFullPath("$PSScriptRoot/../.."),
        [string]$Backup, [string]$Confirmation, [switch]$Preview, [string]$Review, [string]$Query,
        $Lease, [guid]$InterruptedOperation
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $cli = Join-Path $PSScriptRoot '../../apps/Vaw.Instances/bin/cli/Vaw.Instances.exe'
    if (!(Test-Path -LiteralPath $cli -PathType Leaf)) { throw 'Build the instance tool with tools/databases/Build.ps1 first.' }
    $plan = Resolve-VawDatabasePlan -RuntimeRoot $RuntimeRoot -InstallationId $InstallationId
    $runtime = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($RuntimeRoot))
    $lock = Join-Path $runtime 'mcp/bridge.lock'
    $pause = Join-Path $runtime 'installations/bridge.pause'
    $online = $Action -in 'index','find'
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
        $fresh = Resolve-VawDatabasePlan -RuntimeRoot $runtime -InstallationId $InstallationId
        if (($plan | ConvertTo-Json -Compress -Depth 10) -cne ($fresh | ConvertTo-Json -Compress -Depth 10)) {
            throw 'Registration changed while acquiring the maintenance lock.'
        }
        if (!$Preview -and $Action -notin 'check','find') {
            Confirm-VawPrivateStorage -Parent ([IO.Path]::GetDirectoryName($plan.directory))
        }
        foreach ($warning in $plan.warnings) { Write-Warning $warning }
        $plan.definition.routes = $plan.routes
        $request = [ordered]@{action=$Action; directory=$plan.directory; definition=$plan.definition; preview=$Preview.IsPresent}
        foreach ($name in 'Backup','Confirmation','Review','Query') {
            if ($PSBoundParameters.ContainsKey($name)) {
                $value = $PSBoundParameters[$name]
                if ([string]::IsNullOrWhiteSpace($value)) { throw "Missing $name." }
                if ($name -in 'Backup','Review') { $value = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($value) }
                $request[$name.ToLowerInvariant()] = $value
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
