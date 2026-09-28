[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [string]$DocumentationSchemaPath,
    [string]$StateMachineDefinitionPath
)

$ErrorActionPreference = 'Stop'
$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force
Read-VoidAgentRecord -Path $Path -DocumentationSchemaPath $DocumentationSchemaPath -StateMachineDefinitionPath $StateMachineDefinitionPath |
    ConvertTo-Json -Depth 30
