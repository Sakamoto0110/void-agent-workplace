#Requires -Version 7.3
[CmdletBinding()]
param([Parameter(Mandatory)][string]$InstallationId, [string]$RuntimeRoot = [IO.Path]::GetFullPath("$PSScriptRoot/../.."))
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Resolve-Instance.ps1"
. "$PSScriptRoot/PrivateStorage.ps1"
. "$PSScriptRoot/../../src/VoidAgent.Filesystem/Storage.ps1"
$plan = Resolve-VawDatabasePlan -RuntimeRoot $RuntimeRoot -InstallationId $InstallationId
Assert-VawWritableGeneration $RuntimeRoot -RestrictOnly
Confirm-VawPrivateStorage -Parent ([IO.Path]::GetDirectoryName($plan.directory)) -Protect
