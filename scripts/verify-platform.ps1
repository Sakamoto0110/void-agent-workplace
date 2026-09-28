[CmdletBinding()]
param(
    [string]$InfrastructureRoot,
    [string]$ProfilesPath,
    [string[]]$ProfileIds = @(),
    [string[]]$AgentIds = @('codex', 'claude')
)

$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
if (-not $InfrastructureRoot) {
    $InfrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
        $runtimeRoot
    }
    else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
}
if (-not $ProfilesPath) { $ProfilesPath = Join-Path $InfrastructureRoot 'profiles' }
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Validation\VoidAgent.Validation.psm1') -Force

$result = Test-VoidAgentPlatform `
    -InfrastructureRoot $InfrastructureRoot `
    -ProfilesPath $ProfilesPath `
    -ProfileIds $ProfileIds `
    -AgentIds $AgentIds
$result | ConvertTo-Json -Depth 20
if (-not $result.Valid) { exit 1 }
