#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallationId,
    [Parameter(Mandatory)][string]$ProjectRoot,
    [Parameter(Mandatory)]$ArtifactEvent,
    [string]$RuntimeRoot
)
. "$PSScriptRoot/Invoke-Instance.ps1"
Invoke-VawInstance -Action artifact @PSBoundParameters
