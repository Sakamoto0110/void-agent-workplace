param([string]$Phase,[string]$RequestPath,[string]$ResultPath)
$ErrorActionPreference = 'Stop'
$request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json -AsHashtable
$control = Join-Path $env:VAW_DEPLOYMENT_FIXTURE 'qualification-fails'
if (Test-Path -LiteralPath $control) { throw 'Fixture qualification failed.' }
$digests = @{}
$members = @(foreach ($source in $request.sources) {
    $name = $source.profileId
    $packages = "$name.package"
    $text = Get-Content -LiteralPath (Join-Path $source.root 'PROJECT.md') -Raw
    $observed = @($source.dependsOn | ForEach-Object {
        $dependency = Join-Path $request.directory "$_.package"
        (Get-FileHash -LiteralPath $dependency).Hash.ToLowerInvariant()
    })
    [IO.File]::WriteAllText((Join-Path $request.directory $packages),$text)
    $digests[$name] = (Get-FileHash -LiteralPath (Join-Path $request.directory $packages)).Hash.ToLowerInvariant()
    $proofs = @{}
    foreach ($kind in 'build','test','compatibility') {
        $file = "$name.$kind.json"
        @{source=$source.commit; package=$digests[$name]; consumed=$observed} | ConvertTo-Json |
            Set-Content -LiteralPath (Join-Path $request.directory $file)
        $proofs[$kind] = $file
    }
    $proofs += @{profileId=$name;commit=$source.commit;tree=$source.tree;package=@($packages);consumedPackageSha256=$observed}
    $proofs
})
$result = @{id=$request.id;phase=$Phase;status='passed';members=$members}
if ($Phase -eq 'integrated') {
    $locations = (Get-Content -LiteralPath $request.baseline.LocationsPath -Raw | ConvertFrom-Json -AsHashtable).locations
    $null = [IO.Directory]::CreateDirectory($locations.beta)
    Copy-Item -LiteralPath (Join-Path $request.directory 'engine.package') -Destination (Join-Path $locations.beta 'payload.txt')
    @{
        schemaVersion=1; scopeId='deployment-fixture'; description='Integrated fixture'
        artifacts=@(@{id='sdk';locationKey='beta';files=@();dimensions=@{configuration='Release'}
            source=@{commit=($request.sources | Where-Object profileId -eq 'engine').commit;contentId=$null}})
        evidence=@()
    } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $request.directory 'candidate.json')
    $result.candidatePath = 'candidate.json'
}
$result | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResultPath
