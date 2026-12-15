[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('list','resolve')][string]$Action,
    [Alias('ActivationId')][ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$Name
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
try {
    if (($Action -eq 'resolve') -ne [bool]$Name) { throw 'Supply an activation ID for resolve only.' }
    $bundled = Join-Path $PSScriptRoot 'runtime'
    if (Test-Path -LiteralPath $bundled -PathType Container) {
        $runtime = $bundled
        $record = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../runtime.json') -Raw | ConvertFrom-Json
        $infrastructure = $record.sourceRoot
    } else {
        $runtime = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
        $infrastructure = $runtime
    }
    Import-Module (Join-Path $runtime 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    $options = @{InfrastructureRoot=$infrastructure}
    if ($Name) { $options.Id=$Name }
    $response = Get-VoidAgentLocalActivation @options
    if ($Action -eq 'list') {
        # Keep the registration-only collection for lifecycle callers.
        $response.scopes = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $infrastructure)
    } elseif ($response.status -in 'resolved','not_registered') {
        $match = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $infrastructure | Where-Object id -EQ $Name)
        if ($match.Count -gt 1) { throw 'Ambiguous scope identifier.' }
        if ($match.Count) { $response=$match[0] }
    }
    $response | ConvertTo-Json -Depth 10
    if ($response.status -eq 'error') { exit 1 }
    if ($response.status -in 'not_registered','activation_missing') { exit 4 }
    exit 0
} catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json
    exit 1
}
