#Requires -Version 7.5
# Run after tools/databases/Build.ps1. All roots and registrations are synthetic.
param([switch]$WithLicense)
if (!$IsWindows) { return 'SKIP Windows workspace integration.' }
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$source=Split-Path $PSScriptRoot
$tools=Join-Path $source 'tools/databases'
. "$source/scripts/composition/Bootstrap.ps1"
. "$source/src/VoidAgent.Composition/Definition.ps1"
$base=[IO.Directory]::CreateTempSubdirectory('vaw-enroll-').FullName
$runtime=Join-Path $base 'Runtime'
$team=Join-Path $base 'Example'
$review=Join-Path $team '.governance/database-reviews/pack'
$registry=@{schemaVersion=1;activations=@{}}
$workplace=@{schemaVersion=1;displayName='Example';id='shared';governance=@{authority=@{}}
    revision='1';platformVersion='1.0.0.0';profileRevision='1';members=@()}
$manifest=[ordered]@{installation='team';scopes=@();pins=@()}
$recipe=@{schemaVersion=1;name='Example';configurations=@('Release');requiredFiles=@();managed=@();native=@()}
$composition=@{schemaVersion=2;layout='workspace-root';sources=@();dependencies=@();packages=@()}
$target=@{RuntimeRoot=$runtime;InstallationId='team'}
$query=@{RuntimeRoot=$runtime;InstallationId='team';Review=$review}
$index="$tools/Update-DocumentIndex.ps1"
$find="$tools/Find-Document.ps1"
function Save-DocumentFixture([string]$Path,$Value) {
    $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    if ($Value -isnot [string]) { $Value=$Value|ConvertTo-Json -Depth 10 -Compress }
    [IO.File]::WriteAllText($Path,$Value)
}
function Invoke-FixtureGit($Root,[string[]]$Arguments) {
    & git --no-optional-locks -C $Root -c user.name=Fixture -c user.email=example@example.invalid -c core.hooksPath=NUL -c commit.gpgSign=false -c core.autocrlf=false @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git command failed: $($Arguments[0])" }
}
function Save-Pack($Folder,$Scope,$Kind) {
    $nested=$Kind -eq 'project'
    $root=if ($nested) {Join-Path $team $Folder} else {$team}
    $null=[IO.Directory]::CreateDirectory($root)
    Invoke-FixtureGit $root @('init','-q','-b','main','--template=')
    $docs=if($nested){'docs'}else{'Docs'}
    $config=@{scopeId=$Scope;requiredDocuments=@('README.md');tracking=@{version=1;foundation=$true;documents=@()}}
    $selection=@{scope=$Scope;repository=$Folder;default='exclude';sources=@()}
    $hashes=[ordered]@{}
    foreach($name in 'README','ROADMAP','TODO','CHANGELOG','FINDINGS','ISSUES','HISTORY','VALIDATIONS','VALIDATION_REQUIREMENTS'){
        $path=if($name -eq 'README'){'README.md'}else{"$docs/$name.md"}
        $item=if($name -eq 'VALIDATION_REQUIREMENTS'){'requirements'}else{$name.ToLowerInvariant()}
        if($name -ne 'README'){$config.tracking.documents+=@{kind=$item;path=$path}}
        $id="$Scope-$item"
        $body="# $name for $Scope`n`n**Indexing:** include`n**Document ID:** $id`n**Lifecycle:** current`n**Authority role:** evidence`n"
        if($name -eq 'VALIDATIONS'){
            $body+="`n<!-- vaw:block id=`"$id`" -->`n## Integration review`n`n**Record ID:** $id`n`nConfirmed origami $Scope.`n<!-- vaw:end -->`n"
        }
        Save-DocumentFixture "$root/$path" $body
        $hashes[$path]=(Get-FileHash -LiteralPath "$root/$path").Hash
        $selection.sources+=@{id=$id;kind='doc';path=$path;authority='evidence'}
    }
    Save-DocumentFixture "$root/$docs/tracking.json" $config
    $hashes["$docs/tracking.json"]=(Get-FileHash -LiteralPath "$root/$docs/tracking.json").Hash
    $activation="$root/.governance/state/activation.json"
    $origin=[guid]::NewGuid().ToString('N')
    $owner=if($nested){$Scope}else{'team'}
    $registry.activations[$owner]=@{type=$Kind;activationPath=$activation;governanceId=$origin}
    $state=@{schemaVersion=1;type=$Kind;infrastructureRoot=$runtime;id=$owner}
    if($nested){
        $url="https://example.invalid/team/$Scope.git"
        Invoke-FixtureGit $root @('remote','add','origin',$url)
        $state.projectPath=$root
        Save-DocumentFixture "$root/.governance/profile.json" @{schemaVersion=1;profileId=$Scope;id=$owner;infrastructureRoot=$runtime}
        Save-DocumentFixture "$root/.gitignore" '/.governance/'
        Save-DocumentFixture "$root/Example.csproj" '<Project Sdk="Microsoft.NET.Sdk" />'
    }else{
        $state.workplacePath=$root
        $state.workplaceId=$Scope
        Save-DocumentFixture "$root/.governance/workplaces/$Scope/workplace.json" $workplace
        Save-DocumentFixture "$root/workplace.json" $workplace
        Save-DocumentFixture "$root/recipes/solution.json" $recipe
        $composition.recipeSha256=(Get-FileHash "$root/recipes/solution.json").Hash.ToLowerInvariant()
        $composition.workplaceSha256=(Get-FileHash "$root/workplace.json").Hash.ToLowerInvariant()
        Save-DocumentFixture "$root/composition.json" $composition
        Save-DocumentFixture "$root/.gitattributes" '* -text'
        if ($WithLicense) { Save-DocumentFixture "$root/LICENSE" 'Synthetic license' }
        Save-DocumentFixture "$root/.gitignore" (Get-CompositionIgnoreText $docs -WithLicense:$WithLicense)
        [IO.File]::WriteAllBytes("$root/Bootstrap.ps1",(Get-CompositionBootstrapBytes))
    }
    Save-DocumentFixture $activation $state
    Save-DocumentFixture "$root/.governance/state/governance-origin.json" @{id=$owner;governanceId=$origin}
    Invoke-FixtureGit $root @('add','--','.')
    Invoke-FixtureGit $root @('commit','-qm','Synthetic workspace pack')
    $revision=Invoke-FixtureGit $root @('rev-parse','HEAD')
    if($nested){
        $workplace.members+=@{profileId=$Scope;remoteName='origin'}
        $composition.sources+=@{id=$Scope;folder=$Folder;repository=$url;commit=$revision}
        $recipe.managed+=@{member=$Scope;folder=$Folder;source='Example.csproj'}
    }
    $path="$review/$Folder/docs/search-scope.json"
    Save-DocumentFixture $path $selection
    $manifest.scopes+=@{id=$Scope;folder=$Folder;revision=$revision;hashes=$hashes;entries=$selection.sources.Count
        state='clean';manifestHash=(Get-FileHash $path).Hash;statusHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]@()))}
}
function Expect-Refusal([scriptblock]$Action) {
    try { $null=& $Action 2>$null }catch { return }
    throw 'Missing document enrollment refusal.'
}
function Get-SlotIdentity {
    (Get-ChildItem "$team/.governance/databases/buffers" -Filter '*.sqlite' -File | Sort-Object Name | Get-FileHash).Hash -join ','
}
function Test-RecoveryPlan($Name) {
    $copy=Join-Path $base $Name
    $null=& "$tools/Backup-Instance.ps1" @target -Backup $copy
    $restore=& "$tools/Restore-Instance.ps1" @target -Backup $copy -Preview
    if (!$restore.result.confirmation) { throw 'Missing recovery plan.' }
}
try{
    Save-DocumentFixture "$runtime/version.json" @{productId='void-agent-workplace';version='0.17.0.0'}
    Save-DocumentFixture "$runtime/vaw.ps1" ''
    foreach ($name in 'Engine','Library','Editor','Tools') { Save-Pack $name $name.ToLowerInvariant() 'project' }
    Save-Pack 'Example' 'shared' 'workspace'
    Save-DocumentFixture "$runtime/registry/activations.json" $registry
    Save-DocumentFixture "$review/review.json" $manifest
    $instance=& "$tools/New-Instance.ps1" @target
    if($instance.scopes -ne 0 -or $instance.result -ne 'Created'){ throw 'Unexpected original identity.' }
    Test-RecoveryPlan 'before'
    $slots=Get-SlotIdentity
    Expect-Refusal { & $index @query }
    Expect-Refusal { & $find @query -Query 'origami' }
    Expect-Refusal { & $index @query -EnrollWorkspace -Full }
    $hash=$manifest.scopes[0].manifestHash
    $manifest.scopes[0].manifestHash='changed'
    Save-DocumentFixture "$review/review.json" $manifest
    Expect-Refusal { & $index @query -EnrollWorkspace }
    $manifest.scopes[0].manifestHash=$hash
    $original=$manifest.scopes[0].hashes['docs/tracking.json']
    $manifest.scopes[0].hashes['docs/tracking.json']=$null
    Save-DocumentFixture "$review/review.json" $manifest
    Expect-Refusal { & $index @query -EnrollWorkspace }
    $manifest.scopes[0].hashes['docs/tracking.json']=$original
    Save-DocumentFixture "$review/review.json" $manifest
    # A malformed block fails during the first document transaction, after
    # table creation. A corrected pack must still be able to enroll once.
    $good=[IO.File]::ReadAllText("$team/README.md")
    foreach($text in @(($good + "<!-- vaw:end -->"), $good)) {
        Save-DocumentFixture "$team/README.md" $text
        Invoke-FixtureGit $team @('commit','-qm','Exercise rollback','--','README.md')
        $manifest.scopes[-1].revision=Invoke-FixtureGit $team @('rev-parse','HEAD')
        $manifest.scopes[-1].hashes['README.md']=(Get-FileHash "$team/README.md").Hash
        Save-DocumentFixture "$review/review.json" $manifest
        if($text -cne $good){ Expect-Refusal { & $index @query -EnrollWorkspace } }
    }
    $first=(& $index @query -EnrollWorkspace).result
    if($first.documents -ne 45 -or $first.blocks -ne 5 -or $first.notices.Count){ throw 'Expected one complete initial review.' }
    Expect-Refusal { & $index @query -EnrollWorkspace }
    $warm=(& $index @query).result
    if($warm.generation -ne $first.generation -or $warm.parsed -or $warm.removed){ throw 'Expected a warm refresh.' }
    $found=(& $find @query -Query 'origami').result
    $exact=(& $find @query -Scope shared -RecordId shared-validations).result
    if($found.hits.Count -lt 1 -or $exact.text -notmatch 'origami shared'){throw 'Missing selected documents.'}
    Test-RecoveryPlan 'after'
    Save-DocumentFixture "$team/Engine/README.md" 'Drift'
    Expect-Refusal { & $find @query -Query 'origami' }
    if($slots -cne (Get-SlotIdentity)){throw 'Buffer identity changed.'}
    $checked=& "$tools/Test-Instance.ps1" @target
    if($checked.scopes -ne 0 -or $checked.result -ne 'Verified'){throw 'Owner identity changed.'}
    'PASS explicit five-scope enrollment, stale and invalid reviews, FTS, exact reads, warm reuse and immutable owner buffers.'
}finally{
    $dir=Get-Item -LiteralPath $base -Force
    if($dir.Parent.FullName -ine [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        $dir.FullName -cne $base -or $dir.LinkType -or $dir.Name -notlike 'vaw-enroll-*'){throw 'Unexpected test directory.'}
    Remove-Item -LiteralPath $dir.FullName -Recurse -Force
}
