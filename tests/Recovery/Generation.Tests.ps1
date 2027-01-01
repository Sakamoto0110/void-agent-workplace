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
function Get-FixtureState([string]$Directory) {
    (Get-ChildItem -LiteralPath $Directory -Recurse -Force -File | Sort-Object FullName | ForEach-Object {
        "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName).Hash)"
    }) -join "`n"
}

function Test-GenerationPair([string]$HostVersion, [string]$SelectedVersion, [string]$OtherVersion) {
    Write-Output "Inspecting $SelectedVersion with host $HostVersion"
    $directory = Join-Path $base $HostVersion
    $root = Join-Path $directory 'host'
    $workspace = Join-Path $directory 'workspace'
    $activation = Join-Path $workspace '.governance/state/activation.json'
    $edition = Join-Path $root 'installations/deployments/demo-v1'
    $package = Join-Path $edition 'packages/demo/codex'
    $original = Join-Path $directory 'absent/.local/deployments/demo-v1/packages/demo/codex'
    $inventory = Join-Path $edition 'package-inventory.json'
    $manifest = Join-Path $package 'void-package.json'
    $file = Join-Path $package 'data.txt'
    $adapter = @{platformVersion=$SelectedVersion; profileId='demo'; profileRevision=1
        workplace=@{id='demo';revision=2}; agentId='codex'; capabilities=@(@{id='example'}); skills=@('example')}
    Write-Record $manifest $adapter
    [IO.File]::WriteAllText($file,'test')
    $files = @{}
    $files[(Join-Path $original 'void-package.json')] = (Get-FileHash -LiteralPath $manifest).Hash
    $files[(Join-Path $original 'data.txt')] = (Get-FileHash -LiteralPath $file).Hash
    Write-Record $inventory @{roots=@($original);files=$files}
    $selection = @{platformVersion=$SelectedVersion; infrastructureRoot=$root; workplacePath=$workspace
        workplaceRevision=2; profileRevision=1; artifactEdition='demo-v1'; packages=@($package)
        packageInventoryPath=$inventory; packageInventorySha256=(Get-FileHash -LiteralPath $inventory).Hash.ToLowerInvariant()}
    Write-Record $activation $selection
    $versionFile = Join-Path $root 'version.json'
    Write-Record $versionFile @{version=$HostVersion}
    Write-Record (Join-Path $root 'installations/installation.json') @{schemaVersion=1;activationPath=$activation}

    # A standalone registration has a receipt instead of a workspace inventory.
    $project = Join-Path $directory 'project'
    $state = Join-Path $project '.governance/.local'
    $locator = Join-Path $state 'activation.json'
    $standalone = Join-Path $state 'packages/demo/codex'
    $standaloneManifest = Join-Path $standalone 'void-package.json'
    Write-Record $locator @{type='project';id='single';projectPath=$project;infrastructureRoot=$root}
    Write-Record (Join-Path $root 'registry/activations.json') @{schemaVersion=1
        activations=@{single=@{type='project';activationPath=$locator}}}
    Write-Record $standaloneManifest $adapter
    Write-Record (Join-Path $state 'project-setup.json') @{status='completed'; profileId='demo';profileRevision=1
        adapters=@{codex=@{destinationRoot=$standalone;status='validated';capabilityIds=@('example');skills=@('example')}}}

    $before = Get-FixtureState $directory
    $mode = Get-VawGenerationContext $root
    if (!$mode.inspectionOnly -or $mode.hostVersion -cne $HostVersion -or $mode.selectedVersion -cne $SelectedVersion -or
        (Test-VawGenerationInventory $root $selection).files -ne 1 -or
        (Test-VawGenerationInventory $root $selection -Full).files -ne 2) {
        throw 'The compatible selection could not be inspected.'
    }
    Expect-Block { Assert-VawWritableGeneration $root } 'inspection only'
    Expect-Block { Assert-VawWritableGeneration $root -RestrictOnly } 'inspection only'
    Assert-GenerationStatus 10 'warning' 'generation_inspection_only' $true
    $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $output = & $pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot '../../scripts/inspect.ps1') -Action status -InfrastructureRoot $root -Id single
    $report = $output | ConvertFrom-Json -AsHashtable
    if ($LASTEXITCODE -ne 10 -or $report.context.mode -cne 'inspection_only' -or
        $report.checks.packages.status -cne 'adapter_receipt_verified' -or $report.checks.skills.status -cne 'older_adapters_not_executed') {
        throw "Unexpected standalone inspection: $output"
    }
    if ($before -cne (Get-FixtureState $directory)) { throw 'Inspection changed the fixture.' }

    $adapter.platformVersion = $OtherVersion
    Write-Record $standaloneManifest $adapter
    Expect-Block { Test-VawStandaloneGeneration $project $mode.selectedVersion } 'Standalone package differs'
    $selection.platformVersion = $OtherVersion
    Expect-Block { Test-VawGenerationInventory $root $selection -Full } 'different owner, edition or platform'
    Write-Record $activation $selection
    Expect-Block { Get-VawGenerationContext $root } 'Unsupported host'
    Expect-Block { Assert-VawWritableGeneration $root } 'Unsupported host'
    Assert-GenerationStatus 11 'error' 'tree_version_differs' $false
    $selection.platformVersion = $SelectedVersion -replace '\.0$', '.1'
    Write-Record $activation $selection
    Expect-Block { Assert-VawWritableGeneration $root } 'Unsupported host'
    $selection.platformVersion = @($HostVersion, $SelectedVersion)
    Write-Record $activation $selection
    Expect-Block { Assert-VawWritableGeneration $root } 'invalid host or selected'
    [IO.File]::WriteAllText($activation, ('{"platformVersion":"' + $SelectedVersion + '","platformVersion":"' + $HostVersion + '"}'))
    Expect-Block { Assert-VawWritableGeneration $root } 'Ambiguous generation'
    [IO.File]::WriteAllText($versionFile, ('{"Version":"' + $HostVersion + '","version":"' + $SelectedVersion + '"}'))
    Expect-Block { Assert-VawWritableGeneration $root } 'Ambiguous generation'
    Write-Record $versionFile @{version=$HostVersion}
    $selection.platformVersion = $HostVersion
    Write-Record $activation $selection
    Assert-VawWritableGeneration $root

    $selection.platformVersion = $SelectedVersion
    Write-Record $activation $selection
    Write-Record $versionFile @{version=($HostVersion -replace '\.0$', '.1')}
    Expect-Block { Assert-VawWritableGeneration $root } 'Unsupported host'
    Write-Record $versionFile @{version=$SelectedVersion}
    Assert-VawWritableGeneration $root
    if ($SelectedVersion -ceq '0.16.0.0') { $null = Test-VawGenerationInventory $root $selection -Full }
    Write-Record $versionFile @{version=$HostVersion}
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
}

Test-GenerationPair '0.17.0.0' '0.16.0.0' '0.15.0.0'
Test-GenerationPair '1.0.0.0' '0.17.0.0' '0.16.0.0'
Write-Output 'Generation inspection checks passed.'
