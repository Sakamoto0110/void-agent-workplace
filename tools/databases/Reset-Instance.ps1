#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallationId,
    [string]$RuntimeRoot,
    [switch]$Preview,
    [string]$Confirmation
)
. "$PSScriptRoot/Invoke-Instance.ps1"
Invoke-VawInstance -Action recreate @PSBoundParameters
