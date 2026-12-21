#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallationId,
    [string]$RuntimeRoot,
    [Parameter(Mandatory)][string]$Review,
    [Parameter(Mandatory)][string]$Query
)
. "$PSScriptRoot/Invoke-Instance.ps1"
Invoke-VawInstance -Action find @PSBoundParameters
