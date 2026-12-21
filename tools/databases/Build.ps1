#Requires -Version 7.3
# Build the local management tool only. This action never opens an instance.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$project = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../apps/Vaw.Instances'))
& dotnet build "$project/Vaw.Instances.csproj" -c Release --artifacts-path "$project/obj/build" -o "$project/bin/cli" --disable-build-servers --nologo
if ($LASTEXITCODE) { throw 'Database tool build failed.' }
