#Requires -Version 7.5
# Synthetic standalone project and uncommitted work. Requires the local instance CLI.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$tools=Join-Path $PSScriptRoot '../tools/databases'
$base=[IO.Directory]::CreateTempSubdirectory('vaw-project-index-').FullName
$runtime=Join-Path $base 'Runtime'
$root=Join-Path $base 'Standalone'
$review=Join-Path $root '.governance/database-reviews/pack'
$target=@{RuntimeRoot=$runtime;InstallationId='solo'}
$query=@{RuntimeRoot=$runtime;InstallationId='solo';Review=$review}
$update="$tools/Update-DocumentIndex.ps1"
$find="$tools/Find-Document.ps1"
function Save-Fixture([string]$Path,$Value) {
    $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    if ($Value -isnot [string]) { $Value=$Value|ConvertTo-Json -Depth 12 -Compress }
    [IO.File]::WriteAllText($Path,$Value)
}
function Invoke-FixtureGit([string[]]$Arguments) {
    & git --no-optional-locks -C $root -c user.name=Fixture -c user.email=example@example.invalid -c core.hooksPath=NUL -c commit.gpgSign=false -c core.autocrlf=false @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git command failed: $($Arguments[0])" }
}
function Expect-Refusal([scriptblock]$Action) {
    try { $null=& $Action 2>$null }catch { return }
    throw 'Missing standalone enrollment refusal.'
}
function Get-SlotIdentity {
    (Get-ChildItem "$root/.governance/databases/buffers" -Filter '*.sqlite' -File | Sort-Object Name | Get-FileHash).Hash -join ','
}
try {
    Save-Fixture "$runtime/version.json" @{productId='void-agent-workplace';version='0.17.0.0'}
    Save-Fixture "$runtime/vaw.ps1" ''
    $activation="$root/.governance/state/activation.json"
    $origin=[guid]::NewGuid().ToString('N')
    Save-Fixture "$runtime/registry/activations.json" @{schemaVersion=1;activations=@{solo=@{
        type='project';activationPath=$activation;governanceId=$origin}}}
    Save-Fixture $activation @{schemaVersion=1;type='project';id='solo';infrastructureRoot=$runtime;projectPath=$root}
    Save-Fixture "$root/.governance/state/governance-origin.json" @{id='solo';governanceId=$origin}
    Save-Fixture "$root/.governance/profile.json" @{schemaVersion=1;id='solo';profileId='solo';infrastructureRoot=$runtime}
    Invoke-FixtureGit @('init','-q','-b','main','--template=')
    Save-Fixture "$root/.gitignore" "/.governance/*`n!/.governance/tracking/`n"
    Save-Fixture "$root/.gitattributes" '* -text'
    Save-Fixture "$root/source.txt" 'Original unrelated file'
    $tracker='.governance/tracking/checkdocs.json'
    $guide='.governance/tracking/GUIDE.md'
    $todo='.governance/tracking/TODO.md'
    $config=@{scopeId='solo';requiredDocuments=@('README.md',$guide);tracking=@{version=1;foundation=$true;documents=@()}}
    $selection=@{scope='solo';repository='Standalone';default='exclude';sources=@()}
    $hashes=[ordered]@{}
    foreach($name in 'README','ROADMAP','TODO','CHANGELOG','FINDINGS','ISSUES','HISTORY','VALIDATIONS','VALIDATION_REQUIREMENTS'){
        $path=if($name -in 'README','ROADMAP'){"$name.md"}elseif($name -eq 'TODO'){$todo}else{"docs/$name.md"}
        $kind=if($name -eq 'VALIDATION_REQUIREMENTS'){'requirements'}else{$name.ToLowerInvariant()}
        if($name -ne 'README'){$config.tracking.documents+=@{kind=$kind;path=$path}}
        $id="solo-$kind"
        $body="# $name`r`n`r`n**Indexing:** include`r`n**Document ID:** $id`r`n**Lifecycle:** current`r`n**Authority role:** evidence`r`n"
        if($name -in 'TODO','README'){
            $body+="`r`n<!-- vaw:block id=`"$id`" -->`r`n## Original record`r`n`r`n**Record ID:** $id`r`n`r`nCommitted origami $name.`r`n<!-- vaw:end -->`r`n"
        }
        Save-Fixture "$root/$path" $body
        $hashes[$path]=(Get-FileHash "$root/$path").Hash
        $selection.sources+=@{id=$id;kind='doc';path=$path;authority='evidence'}
    }
    Save-Fixture "$root/$tracker" $config
    Save-Fixture "$root/$guide" 'guideonlytext'
    foreach($path in $tracker,$guide){$hashes[$path]=(Get-FileHash "$root/$path").Hash}
    Invoke-FixtureGit @('add','--','.')
    Invoke-FixtureGit @('commit','-qm','Approved standalone pack')
    $head=Invoke-FixtureGit @('rev-parse','HEAD')
    $manifest="$review/Standalone/docs/search-scope.json"
    Save-Fixture $manifest $selection
    $scope=@{id='solo';folder='Standalone';source='committed';revision=$head;hashes=$hashes;entries=9
        state='clean';manifestHash=(Get-FileHash $manifest).Hash;statusHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]@()))}
    $notice=@{installation='solo';pins=@();scopes=@($scope)}
    Save-Fixture "$review/review.json" $notice
    # Both the index and working tree differ from HEAD. Neither may feed the projection.
    Save-Fixture "$root/README.md" 'stagedonly'
    Invoke-FixtureGit @('add','README.md')
    Save-Fixture "$root/README.md" 'unpublishedchange'
    Save-Fixture "$root/source.txt" 'unpublishedchange'
    Save-Fixture "$root/$todo" 'unpublishedchange'
    $before=Invoke-FixtureGit @('status','--porcelain')
    $index=Invoke-FixtureGit @('write-tree')
    $instance=& "$tools/New-Instance.ps1" @target
    if($instance.scopes -ne 0 -or $instance.result -ne 'Created'){ throw 'Unexpected original identity.' }
    $slots=Get-SlotIdentity
    Expect-Refusal { & $update @query }
    Expect-Refusal { & $update @query -EnrollWorkspace }
    Expect-Refusal { & $update @query -EnrollProject -Full }
    foreach($key in 'id','revision','source','state','statusHash','folder'){
        $old=$scope[$key]
        $scope[$key]='unverified'
        Save-Fixture "$review/review.json" $notice
        Expect-Refusal { & $update @query -EnrollProject }
        $scope[$key]=$old
    }
    foreach($path in 'README.md',$guide,$tracker){
        $old=$hashes[$path]
        $hashes[$path]=(Get-FileHash "$root/README.md").Hash
        Save-Fixture "$review/review.json" $notice
        Expect-Refusal { & $update @query -EnrollProject }
        $hashes[$path]=$old
    }
    $sources=$selection.sources
    $selection.sources=$sources[1..8]
    $scope.entries=8
    Save-Fixture $manifest $selection
    $scope.manifestHash=(Get-FileHash $manifest).Hash
    Save-Fixture "$review/review.json" $notice
    Expect-Refusal { & $update @query -EnrollProject }
    $selection.sources=$sources
    $scope.entries=9
    Save-Fixture $manifest $selection
    $scope.manifestHash=(Get-FileHash $manifest).Hash
    Save-Fixture "$review/review.json" $notice
    $first=(& $update @query -EnrollProject).result
    if($first.documents -ne 9 -or $first.blocks -ne 2 -or $first.notices.Count){throw 'Expected one committed pack.'}
    Expect-Refusal { & $update @query -EnrollProject }
    $warm=(& $update @query).result
    if($warm.generation -ne $first.generation -or $warm.parsed -or $warm.removed){ throw 'Expected a warm refresh.' }
    $found=(& $find @query -Query 'origami').result
    if($found.hits.Count -lt 1 -or $found.hits[0].revision -cne $head){throw 'Wrong committed revision.'}
    foreach($key in 'readme','todo'){
        $exact=(& $find @query -Scope solo -RecordId "solo-$key").result
        if(!$exact.text.Contains("Committed origami $($key.ToUpperInvariant()).`r`n")){throw 'Wrong source bytes.'}
    }
    foreach($key in 'unpublishedchange','stagedonly','guideonlytext'){
        if((& $find @query -Query $key).result.hits.Count){throw 'Unexpected source material.'}
    }
    if ($slots -cne (Get-SlotIdentity) -or (& "$tools/Test-Instance.ps1" @target).scopes -ne 0) {throw 'Owner or buffer drift.'}
    $null=& "$tools/Backup-Instance.ps1" @target -Backup "$base/cold"
    if(!(& "$tools/Restore-Instance.ps1" @target -Backup "$base/cold" -Preview).result.confirmation){throw 'No restore preview.'}
    if((Invoke-FixtureGit @('write-tree')) -cne $index -or (Compare-Object $before (Invoke-FixtureGit @('status','--porcelain'))) -or
        [IO.File]::ReadAllText("$root/README.md") -cne 'unpublishedchange'){ throw 'Changed pending work.' }
    Invoke-FixtureGit @('commit','-qm','New head')
    Expect-Refusal { & $find @query -Query 'origami' }
    'PASS standalone committed pack, exact CRLF records, no uncommitted bytes, owner, backup and drift checks.'
}finally{
    $dir=Get-Item -LiteralPath $base -Force
    if($dir.Parent.FullName -ine [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        $dir.FullName -cne $base -or $dir.LinkType -or $dir.Name -notlike 'vaw-project-index-*'){throw 'Unexpected test directory.'}
    Remove-Item -LiteralPath $dir.FullName -Recurse -Force
}
