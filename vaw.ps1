[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('skills')][string]$Command,
    [Parameter(Mandatory = $true, Position = 1)][ValidateSet('list', 'show')][string]$Action,
    [Parameter(Position = 2)][string]$Name,
    [ValidateSet('codex', 'claude')][string]$Agent,
    [string]$RepositoryPath = (Get-Location).Path,
    [string]$BindingsPath,
    [string]$ProfilesPath,
    [switch]$Json
)

$parameters = @{} + $PSBoundParameters
$parameters.Remove('Command')
& (Join-Path $PSScriptRoot 'scripts/skills.ps1') @parameters
exit $LASTEXITCODE
