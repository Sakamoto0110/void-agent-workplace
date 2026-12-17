[CmdletBinding()]
param([Parameter(Mandatory)][string]$LabRoot)

. "$PSScriptRoot\..\Lab\Containment\Common.ps1"
$lab = Get-LabRoot $LabRoot
$root = Get-LabChild $lab "$lab\Evidence\inside"
$evidence = "$(Get-PlainLabPath "$lab\Evidence")\git"
[void][IO.Directory]::CreateDirectory($evidence)
[void](Get-PlainLabPath $evidence)
[void][IO.Directory]::CreateDirectory("$root\git-only")
$base = Get-LabChild $lab "$root\git-only"
$run = [guid]::NewGuid().ToString('N')
$path = "$base\run-$run"
if ([IO.Path]::Exists($path)) { throw 'A new test directory is required.' }
foreach ($relative in 'tests\Deployment\Git','apps\Vaw.Deployment','offline') {
    [void][IO.Directory]::CreateDirectory("$path\$relative")
    [void](Get-LabChild $lab "$path\$relative")
}
foreach ($file in 'Program.cs','GitDelivery.Tests.csproj') {
    [IO.File]::Copy("$PSScriptRoot\$file","$path\tests\Deployment\Git\$file")
}
[IO.File]::Copy("$PSScriptRoot\..\..\..\apps\Vaw.Deployment\GitDelivery.cs","$path\apps\Vaw.Deployment\GitDelivery.cs")
$virtual = "V:\Evidence\inside\git-only\run-$run"
function Invoke-GitTestProcess([string]$Step,[string[]]$Commands) {
    $result = & "$PSScriptRoot\..\Lab\Containment\Invoke-LabProcess.ps1" -LabRoot $lab -WorkingDirectory $path -FilePath "$lab\BuildInputs\dotnet\dotnet.exe" -ArgumentList $Commands -PassThru -TimeoutSeconds 900
    $result | ConvertTo-Json | Out-File -LiteralPath "$evidence\$Step-$run.json" -NoClobber
    if ($result.ExitCode -ne 0 -or $result.TimedOut) { throw "$Step failed. $($result.StdOut) $($result.StdErr)" }
    $result.StdOut
}
Invoke-GitTestProcess 'build' @('build',"$virtual\tests\Deployment\Git\GitDelivery.Tests.csproj",
    '--artifacts-path',"$virtual\build","-p:RestoreSources=$virtual\offline",'-p:UseSharedCompilation=false',
    '--disable-build-servers','--nologo','--verbosity','quiet')
Invoke-GitTestProcess 'app' @("$virtual\build\bin\GitDelivery.Tests\debug\GitDelivery.Tests.dll","$virtual\fixtures")
[IO.File]::Copy((Get-LabChild $lab "$path\fixtures\git-results.json"),"$evidence\run-$run.json")
Write-Output "Receipt saved in $evidence\run-$run.json"
