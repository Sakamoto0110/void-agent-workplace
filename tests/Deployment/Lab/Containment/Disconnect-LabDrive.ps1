# Call only after every user of the private test drive has exited.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$LabRoot)
. (Join-Path $PSScriptRoot 'Common.ps1')
$root=Get-LabRoot $LabRoot
$device=[Vaw.Lab.LabProcess]::Device('V:')
if (!$device) {return}
if ($device -ne ('\??\'+$root)) { throw 'Refusing to release another drive.' }
& "$env:SystemRoot\System32\subst.exe" V: /D
if ($LASTEXITCODE -ne 0 -or [Vaw.Lab.LabProcess]::Device('V:')) {throw 'Laboratory drive still in use.'}
