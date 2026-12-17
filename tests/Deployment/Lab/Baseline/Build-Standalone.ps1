[CmdletBinding()]
param([ValidatePattern('^[0-9a-f]{40}$')][string]$ExpectedBase='29174df6b5500aa2a9de04b1c961cf36f03e8858')
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
if ($env:USERNAME -cne 'VawLab' -or !(Test-Path 'V:\BuildInputs\lab-sid.txt')) { throw 'Requires lab launcher' }
. 'V:\BuildInputs\Registrations\Require-Lab.ps1'
$repo='V:\StandaloneProject'
$dir='V:\Recovery\standalone-build'
$remote='V:\GitRemotes\StandaloneProject.git'
Set-Location -LiteralPath $repo
$base=git rev-parse refs/heads/main
if ($base -cne $ExpectedBase) { throw 'Unexpected standalone fixture' }
if (!(Test-Path "$remote\refs\heads\main")) {
    [void][IO.Directory]::CreateDirectory($remote)
    [IO.File]::WriteAllText("$remote\HEAD","ref: refs/heads/main"+[char]10)
    git -C $remote init --template= --bare
    $pack='V:\Recovery\solo-'+[Guid]::NewGuid().ToString('n')+'.bundle'
    git bundle create $pack HEAD
    git -C $remote bundle unbundle $pack
    git -C $remote update-ref refs/heads/main $base ('0'*40)
}
if ((git -C $remote rev-parse main) -ne $base) { throw 'Remote base changed' }
if (!(git branch --list candidate/qualified)) {
    $env:GIT_INDEX_FILE=Join-Path $env:TEMP 'solo.index'
    git read-tree $base
    $candidate=(git show HEAD:StandaloneProject.csproj) -replace '1\.0\.0','2.0.0'
    $blob=$candidate | git hash-object -w --stdin
    git update-index --add --cacheinfo "100644,$blob,StandaloneProject.csproj"
    $tree=git write-tree
    $new=git -c user.email=fixture@example.invalid -c user.name=Laboratory commit-tree $tree -p $base -m 'Exercise the second standalone version'
    git update-ref refs/heads/candidate/qualified $new ('0'*40)
    Remove-Item Env:GIT_INDEX_FILE
}
$identities=[ordered]@{}
foreach($stage in 'A','B'){
    $ref=if($stage -eq 'A'){'main'}else{'candidate/qualified'}
    $commit=git rev-parse $ref
    $tree=git rev-parse "$ref^{tree}"
    $folder="$dir\$stage"
    [void][IO.Directory]::CreateDirectory($folder)
    foreach ($file in 'Program.cs','StandaloneProject.csproj') {
        git show "${commit}:$file" > "$folder\$file"
    }
    '<configuration><packageSources><clear /></packageSources></configuration>' | Set-Content "$folder\NuGet.Config"
    dotnet publish "$folder\StandaloneProject.csproj" -o "$folder\out" -c Release --nologo -p:UseAppHost=false -p:UseSharedCompilation=false
    dotnet "$folder\out\StandaloneProject.dll" --self-test | Tee-Object -FilePath "$folder\test.log"
    $pins=@(foreach($file in Get-ChildItem "$folder\out" -File | Sort-Object Name){
        @{path=$file.FullName.Substring(3).Replace('\','/');sha256=(Get-FileHash $file).Hash.ToLowerInvariant();size=$file.Length}
    })
    $identities[$stage]=@{projects=@(@{id='StandaloneProject';commit=$commit;tree=$tree;artifacts=$pins;requires=@();consumed=@()
        tests=@(@{path="Recovery/standalone-build/$stage/test.log";sha256=(Get-FileHash "$folder\test.log").Hash.ToLowerInvariant();size=(Get-Item "$folder\test.log").Length})})}
}
@{schemaVersion=1;generations=$identities}|ConvertTo-Json -Depth 30 | Set-Content "$dir\qualification.json"
