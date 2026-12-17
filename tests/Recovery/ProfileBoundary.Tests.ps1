param([Parameter(Mandatory)][string]$Fixture)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'ProfileBoundary.ps1')
if (Test-Path $Fixture) {throw 'Expected a new fixture.'}
[IO.Directory]::CreateDirectory((Join-Path $Fixture 'profiles'))|Out-Null
$root=Join-Path $PSScriptRoot '../..'
Copy-Item (Join-Path $root 'profiles/.gitignore') (Join-Path $Fixture 'profiles/.gitignore')
foreach($name in 'managed-project','local-project'){
    $out=Join-Path $Fixture "profiles/$name"
    [IO.Directory]::CreateDirectory($out)|Out-Null
    Copy-Item -LiteralPath (Join-Path $root "profiles/$name/profile.json") -Destination $out
}
function Test-ExpectedBoundary([bool]$Expected,[string]$Case) {
    $accepted=$false
    try { $accepted=Assert-VawProfileBoundary $Fixture }
    catch { if ($_.Exception.Message -ne 'Consumer content would be published with the generic runtime.') {throw} }
    if ($Expected -ne $accepted) {throw "Unexpected decision for $Case"}
    @{case=$Case;accepted=$accepted}
}
$rows=@(Test-ExpectedBoundary $true 'template-only archive')
$obsolete = Join-Path $Fixture 'profiles/local-project/worktree-closure.json'
[IO.File]::WriteAllText($obsolete,'{}')
try { $rows+=Test-ExpectedBoundary $false 'retired file in template' }
finally { Remove-Item -LiteralPath $obsolete }
git -C $Fixture init --quiet --initial-branch=main
[IO.Directory]::CreateDirectory((Join-Path $Fixture 'profiles/fixture-private'))|Out-Null
[IO.File]::WriteAllText((Join-Path $Fixture 'profiles/fixture-private/profile.json'),'{}')
$rows+=Test-ExpectedBoundary $true 'private ignored'
git -C $Fixture add --force -- profiles/fixture-private/profile.json
if ($LASTEXITCODE -ne 0) {throw 'Could not stage the synthetic sentinel.'}
$rows+=Test-ExpectedBoundary $false 'private staged'
[IO.File]::WriteAllText((Join-Path $Fixture 'results.json'),($rows|ConvertTo-Json))
$rows|ConvertTo-Json -Compress
