#Requires -Version 7.5
# Exercise invalid variants of real reviewed inputs in memory. The Git tree,
# member checkouts, selectors, tool installations and grants stay untouched.
param([string]$Root,[string]$DefinitionRoot)
if (!$Root -and !$DefinitionRoot) { return 'SKIP: supply the workspace and definition roots.' }
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$runtime = Split-Path $PSScriptRoot
foreach ($part in 'Transaction','Definition','Authority','FreshSources','Requirements') {
    . (Join-Path $runtime "src/VoidAgent.Composition/$part.ps1")
}
. (Join-Path $runtime 'scripts/composition/Solutions.ps1')
$Root = (Resolve-Path -LiteralPath $Root).Path
$DefinitionRoot = (Resolve-Path -LiteralPath $DefinitionRoot).Path
$revision = (Get-CompositionGitState $DefinitionRoot).Commit
$initial = Read-CompositionDefinition $DefinitionRoot $revision
$observed = @(Get-CompositionSources $Root $initial.Definition)
if ($observed.Count -lt 2 -or !$initial.Definition.packages.Count) { throw 'Supply multiple members and an external package.' }
$assertions = 0
function Assert-Refusal([scriptblock]$Call,[string]$Why) {
    try { $null = & $Call }
    catch {
        if ($_.Exception.Message -notmatch $Why) { throw }
        $script:assertions++
        return
    }
    throw "Expected refusal matching '$Why'."
}
function Copy-Input($InputObject) {
    Read-CompositionJson (ConvertTo-Json -InputObject $InputObject -Depth 32)
}
$w = $initial.Workplace
$d = $initial.Definition
Assert-Refusal { Assert-CompositionPublicText "Output root $Root" } 'private state'
Assert-Refusal { Assert-CompositionPublicText 'Refer to .governance/state/activation.json' } 'private state'
Assert-Refusal { Read-CompositionJson '{"a":{"Name":1,"name":2}}' } 'duplicate property'
Assert-Refusal { Read-CompositionDefinition $DefinitionRoot ('0' * 40) } 'reviewed composition revision'
$bad = Copy-Input $w
$bad.members += $bad.members[0]
Assert-Refusal { Get-CompositionOrder $bad $d } 'duplicate owner'
$bad = Copy-Input $d
$bad.sources[0].folder = $bad.sources[1].folder.ToUpperInvariant()
Assert-Refusal { Get-CompositionOrder $w $bad } 'ambiguous'
$bad = Copy-Input $d
$bad.sources[0].repository = 'https://user@invalid.example/owner/repo.git'
Assert-Refusal { Get-CompositionOrder $w $bad } 'portable'
$bad = Copy-Input $d
$bad.sources[0].commit = 'main'
Assert-Refusal { Get-CompositionOrder $w $bad } 'portable'
$bad = Copy-Input $d
$bad.sources[0].installation = $Root
Assert-Refusal { Get-CompositionOrder $w $bad } 'unreviewed'
$bad = Copy-Input $d
$bad.packages[0].manifest = 'SDKs/../state/manifest.json'
Assert-Refusal { Get-CompositionOrder $w $bad } 'portable'
$bad = Copy-Input $initial.Recipe
$bad.machine = $Root
Assert-Refusal { Assert-CompositionRecipe $bad $d } 'unreviewed'
$a,$b = $d.sources.id[0..1]
$bad = Copy-Input $d
$bad.dependencies = @(@{kind='documentation';consumer=$a;requires=$b},@{kind='documentation';consumer=$b;requires=$a})
if (@(Get-CompositionOrder $w $bad).Count -ne $observed.Count) { throw 'Document links affected order.' }
$assertions++
$bad.dependencies[0].kind = $bad.dependencies[1].kind = 'build'
Assert-Refusal { Get-CompositionOrder $w $bad } 'cycle'
$bad = Copy-Input $d
$bad.dependencies += @{kind='build';consumer=$a;requires='unregistered-owner'}
Assert-Refusal { Get-CompositionOrder $w $bad } 'unknown dependency'
$bad = Copy-Input $observed
$bad[0].Dirty = $true
Assert-Refusal { Get-CompositionMemberMap $initial $bad qualified } 'clean checkout'
$members = Get-CompositionMemberMap $initial $bad development
if ($members.Count -ne $observed.Count) { throw 'Development lost a member.' }
$assertions++
$bad[0].Dirty = $false
$bad[0].Commit = '0' * 40
Assert-Refusal { Get-CompositionMemberMap $initial $bad qualified } 'reviewed commit'
# A standalone checkout with an identical label cannot become a member by name.
$bad[0].Remote = 'https://invalid.example/standalone/' + $bad[0].Folder + '.git'
Assert-Refusal { Get-CompositionMemberMap $initial $bad development } 'identity mismatch'
$bad = Copy-Input $d
$bad.packages[0].sha256 = '0' * 64
Assert-Refusal { Get-CompositionPackages $Root $bad $members qualified } 'digest mismatch|changed package pin'
$bad = Copy-Input $d
$other = Copy-Input $bad.packages[0]
$other.id += '-conflicting'
$other.sha256 = '0' * 64
$bad.packages = @($bad.packages[0],$other)
if (!$other.Contains('selector')) {
    Assert-Refusal { Get-CompositionPackages $Root $bad $members qualified } 'incompatible requirements'
}
$again = Read-CompositionDefinition $DefinitionRoot $revision
if ((Get-CompositionObjectDigest $initial.Definition) -cne (Get-CompositionObjectDigest $again.Definition)) {
    throw 'Definition changed during validation.'
}
[pscustomobject]@{ Assertions=$assertions; Revision=$revision; Members=$members.Count }
