[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('lookup', 'snapshot', 'import', 'mount', 'verify', 'unlock', 'adopt', 'register-build')]
    [string]$Action,
    [string]$Key,
    [string]$RepositoryPath,
    [string]$Revision = 'HEAD',
    [string]$SourcePath,
    [ValidateSet('source-snapshot', 'tool', 'package', 'build-output', 'fixture')][string]$Kind,
    [string]$Description,
    [string]$Destination,
    [string]$AttemptId,
    [string]$ViewPath,
    [string]$Path,
    [long]$MinimumBytes = 1MB,
    [string]$StoreRoot
)

$ErrorActionPreference = 'Stop'
$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.SharedStore\VoidAgent.SharedStore.psm1') -Force

function Assert-Arguments {
    param([string[]]$Names)
    foreach ($name in $Names) {
        if ([string]::IsNullOrWhiteSpace((Get-Variable -Name $name -ValueOnly))) {
            throw "Action '$Action' requires -$name."
        }
    }
}

$store = @{}
if ($StoreRoot) { $store.StoreRoot = $StoreRoot }
$result = switch ($Action) {
    'lookup' {
        Assert-Arguments @('Key')
        Get-VoidAgentSharedEntry -Key $Key @store
    }
    'snapshot' {
        Assert-Arguments @('RepositoryPath')
        Save-VoidAgentGitSnapshot -RepositoryPath $RepositoryPath -Revision $Revision @store
    }
    'import' {
        Assert-Arguments @('SourcePath', 'Kind', 'Description')
        Import-VoidAgentSharedTree -SourcePath $SourcePath -Kind $Kind -Description $Description -Key $Key @store
    }
    'mount' {
        Assert-Arguments @('Key', 'Destination', 'AttemptId')
        Mount-VoidAgentSharedEntry -Key $Key -Destination $Destination -AttemptId $AttemptId @store
    }
    'verify' {
        Assert-Arguments @('Key')
        Test-VoidAgentSharedEntry -Key $Key -ViewPath $ViewPath @store
    }
    'unlock' {
        Assert-Arguments @('Path')
        Unlock-VoidAgentSharedFile -Path $Path @store
    }
    'adopt' {
        Assert-Arguments @('Path', 'AttemptId')
        Invoke-VoidAgentSharedAdoption -AttemptPath $Path -AttemptId $AttemptId -MinimumBytes $MinimumBytes `
            -WhatIf:$WhatIfPreference @store
    }
    'register-build' {
        Assert-Arguments @('Path', 'AttemptId')
        Register-VoidAgentSharedBuildTree -Path $Path -AttemptId $AttemptId @store
    }
}
$result | ConvertTo-Json -Depth 6
if ($Action -eq 'verify' -and -not $result.valid) { exit 1 }
