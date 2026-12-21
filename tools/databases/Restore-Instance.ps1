#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallationId,
    [string]$RuntimeRoot,
    [Parameter(Mandatory)][string]$Backup,
    [switch]$Preview,
    [string]$Confirmation
)
. "$PSScriptRoot/Invoke-Instance.ps1"
Invoke-VawInstance -Action restore @PSBoundParameters
