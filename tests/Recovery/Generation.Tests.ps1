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
function Assert-GenerationStatus([int]$ExitCode, [string]$Status, [string]$Issue, [bool]$InspectionOnly, [string]$ErrorMessage) {
    $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $output = & $pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot '../../scripts/installation.ps1') -Action status -InfrastructureRoot $root
    $code = $LASTEXITCODE
    $report = $output | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExitCode -or $report.status -cne $Status -or
        ($Issue -and ($report.inspectionOnly -ne $InspectionOnly -or $Issue -cnotin $report.issues.code)) -or
        ($ErrorMessage -and $report.message -notmatch $ErrorMessage)) {
        throw "Unexpected generation status (exit $code): $output"
    }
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
    packageInventoryPath=$inventory; packageInventorySha256=(Get-FileHash $inventory).Hash.ToLowerInvariant()}
Write-Record $activation $selection
Write-Record (Join-Path $root 'version.json') @{version='0.17.0.0'}
Write-Record (Join-Path $root 'installations/installation.json') @{schemaVersion=1;activationPath=$activation}
if (!(Get-VawGenerationContext $root).inspectionOnly -or (Test-VawGenerationInventory $root $selection -Full).files -ne 2) {
    throw 'The compatible selection could not be inspected.'
}
Expect-Block { Assert-VawWritableGeneration $root } 'inspection only'
Assert-GenerationStatus 10 'warning' 'generation_inspection_only' $true
$selection.platformVersion='0.15.0.0'
Write-Record $activation $selection
Expect-Block { Get-VawGenerationContext $root } 'Unsupported host'
Expect-Block { Assert-VawWritableGeneration $root } 'Unsupported host'
Assert-GenerationStatus 11 'error' 'tree_version_differs' $false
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
Assert-GenerationStatus 1 'tool_error' -ErrorMessage 'inventory differs'
Write-Record (Join-Path $root '.local/installation.json') @{schemaVersion=1;activationPath=$activation}
Expect-Block { Get-VawGenerationContext $root } 'Conflicting Selection'
Assert-GenerationStatus 1 'tool_error' -ErrorMessage 'Conflicting Selection'
Write-Output 'Generation inspection checks passed.'
