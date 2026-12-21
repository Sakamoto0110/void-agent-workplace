#Requires -Version 7.3
# Developer smoke test for the standard desktop application. Nothing is installed.
[CmdletBinding()]
param([switch]$Render)
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'Control Center requires Windows and the .NET 10 Desktop SDK.' }
$project = Join-Path $PSScriptRoot '../Vaw.Setup/Vaw.Setup.csproj'
$artifacts = Join-Path $PSScriptRoot 'obj/check'
$output = Join-Path $PSScriptRoot 'bin/check'
. "$PSScriptRoot/../Toolchain.ps1"
foreach ($path in $output,$artifacts) {
    Assert-VawLocalPath $path
    if (Test-Path -LiteralPath $path) { $null = Get-VawToolFiles $path }
}
& dotnet build $project -c Release --artifacts-path $artifacts -o $output --disable-build-servers --nologo --verbosity quiet
if ($LASTEXITCODE) { throw 'Control Center build failed.' }
$assembly = Join-Path $output 'Vaw.Setup.dll'
$options = @('-AssemblyPath', $assembly)
if ($Render) { $options += '-Render' }
& pwsh -NoProfile -NonInteractive -STA -File "$PSScriptRoot/Verify.ps1" @options
if ($LASTEXITCODE) { throw 'Control Center verification failed.' }
