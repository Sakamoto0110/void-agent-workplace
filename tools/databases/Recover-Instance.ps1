#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallationId,
    [string]$RuntimeRoot,
    [guid]$InterruptedOperation
)
. "$PSScriptRoot/Invoke-Instance.ps1"
Invoke-VawInstance -Action recover @PSBoundParameters
