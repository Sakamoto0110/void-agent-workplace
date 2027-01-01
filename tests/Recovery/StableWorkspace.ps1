# Private helper for stable_upgrade.py. Only operate inside a fresh lab.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('old','next')][string]$Edition)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$lab = [IO.Path]::GetFullPath($PWD.Path)
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$runtime = Join-Path $lab 'runtime'
$folder = Join-Path $lab 'example'
$old = $Edition -ceq 'old'
$version = if ($old) { '0.17.0.0' } else { '1.0.0.0' }
$revision = if ($old) { '1' } else { '2' }
$governance = Join-Path $folder '.governance'
$profiles = Join-Path $governance 'profiles'
$staged = if ($old) { $governance } else { Join-Path $lab '1.0.0.0/example/.governance' }
$workplaces = Join-Path $staged 'workplaces'
$bindings = Join-Path $runtime "registry/bindings/$Edition/bindings.json"
$generation = Join-Path $runtime "installations/deployments/$Edition"
$sampleProfile = Join-Path $source 'tests/fixtures/synthetic-profile/profiles/sample'
$ids = @('alpha','beta')
. (Join-Path $source 'tests/fixtures/Workplace.ps1')

if ([IO.Path]::GetFileName($lab) -cnotmatch '^vaw-upgrade-[A-Za-z0-9_-]+$' -or
    $env:VAW_SETUP_SETTINGS_DIR -cne (Join-Path $lab 'VAW_SETUP_SETTINGS_DIR') -or
    (Read-Json "$runtime/version.json").version -cne $version -or
    (Test-Path -LiteralPath "$runtime/installations") -or (Test-Path -LiteralPath "$runtime/registry") -or
    (Test-Path -LiteralPath "$runtime/.local") -or (Test-Path -LiteralPath $staged)) {
    throw 'Expected a newly staged test runtime and unused synthetic governance destination.'
}
foreach ($module in 'Filesystem','Adapters','Workplace','Activation') {
    Import-Module "$runtime/src/VoidAgent.$module/VoidAgent.$module.psm1"
}
if ($old) {
    [void][IO.Directory]::CreateDirectory($profiles)
    foreach ($id in $ids) {
        New-MemberProfile $id
        New-MemberRepository $folder $id | Out-Null
    }
}
[void][IO.Directory]::CreateDirectory($workplaces)
[void][IO.Directory]::CreateDirectory((Split-Path -Parent $bindings))
New-Workplace 'group' $ids -Revision $revision -Version $version
$registration = @{WorkplacePath=$folder; WorkplaceId='group'; WorkplaceRevision=$revision
    BindingsPath=$bindings; ProfilesPath=$profiles; WorkplacesPath=$workplaces}
$binding = Register-VoidAgentWorkplaceBinding @registration
if ($binding.status -cne 'registered') { throw "Unexpected registration status $($binding.status)" }
$path = Join-Path $governance 'state/activation.json'
if ($old) {
    $owner = Register-VoidAgentLocalActivation -Root $folder -Type workspace -Id group -InfrastructureRoot $runtime
    if ($owner.activationPath -cne $path) { throw 'Unexpected activation path.' }
    foreach ($id in $ids) {
        Register-VoidAgentLocalActivation -Root "$folder/$id" -Type project -Id $id -InfrastructureRoot $runtime `
            -DefinitionRoot $profiles -DefinitionId $id | Out-Null
    }
}
$selection = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
if ($selection.id -cne 'group' -or $selection.infrastructureRoot -cne $runtime -or
    $selection.workplacePath -cne $folder -or (!$old -and $selection.platformVersion -cne '0.17.0.0')) {
    throw 'Unexpected workspace preimage.'
}
$packages = @(foreach ($id in $ids) {
    $composition = Read-Json "$profiles/$id/composition.json"
    if (@($composition.capabilities | Where-Object id -In 'worktree-closure','workspace-deployment','deployment').Count) {
        throw 'Unexpected capability in the synthetic profile.'
    }
    foreach ($agent in 'codex','claude') {
        $destination = Join-Path $generation "packages/$id/$agent"
        Install-VoidAgentProfileAdapter -ProfilePath "$profiles/$id/profile.json" -Adapter $agent `
            -DestinationRoot $destination -BindingsPath $bindings -WorkplaceId group -WorkplacesPath $workplaces | Out-Null
        $destination
    }
})
$resolved = Resolve-VoidAgentWorkplaceBinding -WorkplacePath $folder -BindingsPath $bindings `
    -ProfilesPath $profiles -WorkplacesPath $workplaces -PackageRoot $packages
if ($resolved.status -cne 'workplace_bound' -or !$resolved.packages.checked -or
    $resolved.platformVersion -cne $version -or $resolved.workplaceRevision -cne $revision) {
    throw 'The staged reader did not verify its four installed packages.'
}
$files = @{}
foreach ($package in $packages) {
    foreach ($file in Get-ChildItem -LiteralPath $package -File -Force -Recurse) {
        $files[$file.FullName] = (Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant()
    }
}
$inventory = Join-Path $generation 'package-inventory.json'
Write-Json @{roots=$packages;files=$files} $inventory
$selection.packages = $packages
$selection.packageInventoryPath = $inventory
$selection.packageInventorySha256 = (Get-FileHash -LiteralPath $inventory).Hash.ToLowerInvariant()
$selection.artifactEdition = $Edition
$selection.platformVersion = $version
$selection.profileRevision = '1'
$selection.workplaceRevision = $revision
$selection.bindingsPath = $bindings
[void][IO.Directory]::CreateDirectory("$staged/state")
Write-Json $selection "$staged/state/activation.json"
if ($old) {
    Write-Json @{schemaVersion=1;activationPath=$path} "$runtime/installations/installation.json"
    $current = Get-VoidAgentOwnerPolicy -RuntimeRoot $runtime -Path $folder
    Set-VoidAgentOwnerPolicy -RuntimeRoot $runtime -Id group -Path $folder -ExpectedToken $current.token -Rules @('protectRemoval') | Out-Null
}
@{packages=$packages.Count;files=$files.Count;version=$version} | ConvertTo-Json
