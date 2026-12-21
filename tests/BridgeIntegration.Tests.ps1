#Requires -Version 7.2
[CmdletBinding()]
param([string]$Python = 'python')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root '.local/bridge-integration-build'
dotnet build "$root/apps/Vaw.Instances/Vaw.Instances.csproj" -c Release --artifacts-path $build --nologo
if ($LASTEXITCODE) { throw 'Could not build the managed instance host.' }
& $Python -B "$PSScriptRoot/bridge-integration.py" "$build/bin/Vaw.Instances/release/Vaw.Instances.exe"
if ($LASTEXITCODE) { throw 'Offline integration rehearsal failed.' }
