[CmdletBinding()]
param([Parameter(Mandatory)][string]$LabRoot)
. (Join-Path $PSScriptRoot 'Common.ps1')
$root=Get-LabRoot $LabRoot
$homePath=Get-LabChild $root "$root\Containment\Child"
$proof=Get-PlainLabPath "$root\Evidence\containment"
$attempt=[guid]::NewGuid().ToString('N')
$work="$homePath\Toolchain-$attempt"
$null=New-Item -ItemType Directory -Path $work
[IO.File]::Copy("$PSScriptRoot\Probe-Toolchain.ps1","$work\probe.ps1",$false)
$cli=Join-Path $PSScriptRoot 'Invoke-LabProcess.ps1'
$r=& $cli -LabRoot $root -WorkingDirectory $work -FilePath "$root\BuildInputs\pwsh\pwsh.exe" -ArgumentList @(
    '-NoLogo','-NonInteractive','-NoProfile','-File',"$work\probe.ps1"
) -PassThru -TimeoutSeconds 180
$r | ConvertTo-Json -Depth 4|Out-File "$proof\toolchain-$attempt.json" -NoClobber
"$work"
$r|Format-List
if ($r.ExitCode -ne 0) {throw 'Toolchain check failed. See the lab evidence.'}
