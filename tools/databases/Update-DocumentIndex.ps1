#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallationId,
    [string]$RuntimeRoot,
    [Parameter(Mandatory)][string]$Review,
    [switch]$Full,
    [switch]$EnrollWorkspace
)
. "$PSScriptRoot/Invoke-Instance.ps1"
Invoke-VawInstance -Action index @PSBoundParameters
