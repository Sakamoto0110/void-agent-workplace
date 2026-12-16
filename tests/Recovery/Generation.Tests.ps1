# Synthetic, offline checks. No installed code or registered projects are needed.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Fixture)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../../src/VoidAgent.Filesystem/Storage.ps1')
$base = [IO.Path]::GetFullPath($Fixture)
if (Test-Path -LiteralPath $base) { throw 'Supply an unused fixture directory.' }
function Write-Record([string]$Path, $Record) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
    [IO.File]::WriteAllText($Path, ($Record | ConvertTo-Json -Depth 16))
}
function Expect-Block([scriptblock]$Action, [string]$Reason) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        Write-Output "Blocked as expected ($Reason)"
        return
    }
    throw "Expected a rejection matching $Reason"
}
$root = Join-Path $base 'host'
$workspace = Join-Path $base 'workspace'
$activation = Join-Path $workspace '.governance/state/activation.json'
$edition = Join-Path $root 'installations/deployments/demo-v1'
$package = Join-Path $edition 'packages/demo/codex'
$original = Join-Path $base 'absent/.local/deployments/demo-v1/packages/demo/codex'
$inventory = Join-Path $edition 'package-inventory.json'
$manifest = Join-Path $package 'void-package.json'
$file = Join-Path $package 'data.txt'
Write-Record $manifest @{platformVersion='0.16.0.0'; profileId='demo'; profileRevision=1
    workplace=@{id='demo';revision=2}; agentId='codex'; capabilities=@(@{id='example'})}
[IO.File]::WriteAllText($file,'test')
$files = @{}
$files[(Join-Path $original 'void-package.json')] = (Get-FileHash $manifest).Hash
$files[(Join-Path $original 'data.txt')] = (Get-FileHash $file).Hash
Write-Record $inventory @{roots=@($original);files=$files}
$selection = @{platformVersion='0.16.0.0'; infrastructureRoot=$root; workplacePath=$workspace
    workplaceRevision=2; profileRevision=1; artifactEdition='demo-v1'; packages=@($package)
    packageInventoryPath=$inventory; packageInventorySha256=(Get-FileHash $inventory).Hash}
Write-Record $activation $selection
Write-Record (Join-Path $root 'version.json') @{version='0.17.0.0'}
Write-Record (Join-Path $root 'installations/installation.json') @{schemaVersion=1;activationPath=$activation}
if (!(Get-VawGenerationContext $root).inspectionOnly -or (Test-VawGenerationInventory $root $selection -Full).files -ne 2) {
    throw 'The compatible selection could not be inspected.'
}
Expect-Block { Assert-VawWritableGeneration $root } 'inspection only'
$selection.platformVersion='0.15.0.0'
Write-Record $activation $selection
Expect-Block { Get-VawGenerationContext $root } 'Unsupported host'
$selection.platformVersion='0.16.0.0'
Write-Record $activation $selection
$selection.profileRevision=3
Expect-Block { Test-VawGenerationInventory $root $selection } 'Invalid or retired'
$selection.profileRevision=1
[IO.File]::WriteAllText($file,'drift')
Expect-Block { Test-VawGenerationInventory $root $selection -Full } 'Package file differs'
[IO.File]::AppendAllText($manifest,' ')
Expect-Block { Test-VawGenerationInventory $root $selection } 'Manifest differs'
[IO.File]::AppendAllText($inventory,' ')
Expect-Block { Test-VawGenerationInventory $root $selection } 'inventory differs'
Write-Record (Join-Path $root '.local/installation.json') @{schemaVersion=1;activationPath=$activation}
Expect-Block { Get-VawGenerationContext $root } 'Conflicting Selection'
Write-Output 'Generation inspection checks passed.'
