# Reproduce a cleared virtual member policy and its effect on registration.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Fixture, [string]$RuntimeRoot)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if (![IO.Path]::IsPathFullyQualified($Fixture) -or (Test-Path -LiteralPath $Fixture)) {
    throw 'Supply a new absolute fixture directory.'
}
$source = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
if (!$RuntimeRoot) { $RuntimeRoot=$source }
$root = Join-Path $Fixture 'runtime'
$folder = Join-Path $Fixture 'workspace'
$profiles = Join-Path $folder '.governance/profiles'
$workplaces = Join-Path $folder '.governance/workplaces'
$sampleProfile = Join-Path $source 'tests/fixtures/synthetic-profile/profiles/sample'
$env:GIT_CONFIG_GLOBAL = if ($IsWindows) { 'NUL' } else { '/dev/null' }
$env:GIT_CONFIG_NOSYSTEM = '1'
$env:GIT_ALLOW_PROTOCOL = ''
$env:GIT_NO_LAZY_FETCH = '1'
$env:GIT_TERMINAL_PROMPT = '0'
. "$source/tests/fixtures/Workplace.ps1"
New-Item -ItemType Directory -Path "$root/profiles",$profiles,$workplaces | Out-Null
foreach ($name in 'src','version.json','schemas','contracts','capabilities','adapters') {
    Copy-Item -LiteralPath "$RuntimeRoot/$name" -Destination $root -Recurse
}
$platformVersion = (Read-Json "$root/version.json").version
Import-Module "$root/src/VoidAgent.Workplace/VoidAgent.Workplace.psm1"
Import-Module "$root/src/VoidAgent.Activation/VoidAgent.Activation.psm1"
foreach ($id in 'first','second') {
    New-MemberProfile $id
    New-MemberRepository $folder $id | Out-Null
}
New-Workplace group @('first','second')
$bindings = Use-Registry 'test'
$registration = @{WorkplacePath=$folder; WorkplaceId='group'; WorkplaceRevision='1'
    BindingsPath=$bindings; ProfilesPath=$profiles; WorkplacesPath=$workplaces}
$null = Register-VoidAgentWorkplaceBinding @registration
$owner = Register-VoidAgentLocalActivation -Id group -Type workspace -InfrastructureRoot $root -Root $folder
$selection = Get-Content -LiteralPath $owner.activationPath -Raw | ConvertFrom-Json -AsHashtable
$selection.bindingsPath = $bindings
Write-Json $selection $owner.activationPath
function Read-TestIndex {
    Get-Content -LiteralPath $owner.indexPath -Raw | ConvertFrom-Json -AsHashtable
}
function Set-TestPolicy([string]$Id, [string[]]$Rules) {
    $path = if ($Id -eq 'group') { $folder } else { Join-Path $folder $Id }
    $policy = Get-VoidAgentOwnerPolicy -RuntimeRoot $root -Path $path
    Set-VoidAgentOwnerPolicy -RuntimeRoot $root -Path $path -Id $Id -Rules $Rules -ExpectedToken $policy.token
}
function Register-TestMember {
    Register-VoidAgentLocalActivation -InfrastructureRoot $root -Id first -Root "$folder/first" -Type project -DefinitionRoot $profiles -DefinitionId first
}
$null = Set-TestPolicy group @('protectRemoval')
$null = Set-TestPolicy first @('blockClaude')
$null = Set-TestPolicy second @('blockCodex')
try { Register-TestMember | Out-Null; throw 'Active policy was bypassed.' }
catch { if ($_.Exception.Message -notmatch 'Reconcile the workspace member policy') { throw } }
'PASS registration cannot bypass a real member policy'
$cleared = Set-TestPolicy first @()
$policies = (Read-TestIndex).activations.group.memberPolicies
if ($cleared.own.Count -or 'protectRemoval' -notin $cleared.inherited -or $policies.Contains('first') -or
    'blockCodex' -notin $policies.second.rules) { throw 'A sibling or inherited policy was lost, or an empty key remains.' }
'PASS empty save removes only the selected member policy'
$null = Set-TestPolicy second @()
if ((Read-TestIndex).activations.group.Contains('memberPolicies')) { throw 'Empty member policy container.' }
# An explicit empty save should also reconcile an empty record left by older hosts.
$index = Read-TestIndex
$index.activations.group.memberPolicies = @{first=@{profileId='first';root=(Join-Path $folder 'first');rules=@()}}
Write-Json $index $owner.indexPath
$null = Set-TestPolicy first @()
$null = Set-TestPolicy first @()
if ((Read-TestIndex).activations.group.Contains('memberPolicies')) { throw 'Old empty policy remains.' }
'PASS repeated clears reconcile older empty records'
$null = Register-TestMember
$item = Resolve-VoidAgentScope -InfrastructureRoot $root -Id first -Path "$folder/first"
if (!$item.registered -or $item.ownerId -cne 'group' -or $item.identityState -cne 'verified') {
    throw 'Registration did not preserve membership and identity.'
}
'PASS registration succeeds with verified membership after clearing'
