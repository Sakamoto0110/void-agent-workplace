#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallationId,
    [string]$RuntimeRoot
)
. "$PSScriptRoot/Invoke-Instance.ps1"
Invoke-VawInstance -Action update @PSBoundParameters
