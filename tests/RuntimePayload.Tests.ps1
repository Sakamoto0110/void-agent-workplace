# Only synthetic files in an isolated repository. No local installation required.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Fixture)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../apps/RuntimePayload.ps1"
if (![IO.Path]::IsPathFullyQualified($Fixture) -or (Test-Path -LiteralPath $Fixture)) {
    throw 'Choose a new absolute fixture directory.'
}
$root = [IO.Directory]::CreateDirectory($Fixture).FullName
function Invoke-FixtureGit {
    & git -C $root -c core.hooksPath=NUL -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgSign=false @args
    if ($LASTEXITCODE) { throw 'Failed to prepare the package fixture.' }
}
function Add-FixtureInput([string]$Name) {
    $file = Join-Path $root $Name
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file,'synthetic')
}
function Assert-PayloadRejected([string]$Reason) {
    try { $null = Get-VawRuntimeInputs $root }
    catch { if ($_.Exception.Message -notmatch $Reason) { throw }; return }
    throw "Missing rejection for $Reason."
}
Invoke-FixtureGit init -q -b main
$allowed = @('version.json','docs/guide.md','scripts/read.ps1','operations/installation.ps1',
    'contracts/worktrees/worktree-release.md','profiles/managed-project/profile.json')
$private = @('docs/workspace-relocation-plan.md','docs/search-scope.json','docs/deployment-1-plan.md','profiles/custom/profile.json',
    'operations/tracking/history.md','workplaces/sample/workplace.json','policies/deployment/owner-release')
foreach ($name in $allowed + $private) { Add-FixtureInput $name }
Invoke-FixtureGit add -f .
Invoke-FixtureGit commit -qm 'Synthetic package inputs'
Add-FixtureInput 'examples/local-note.md'
Add-FixtureInput 'scripts/local-output.json'
$actual = @(Get-VawRuntimeInputs $root)
if (Compare-Object $allowed $actual -CaseSensitive) { throw 'Runtime package membership differs from the fixture.' }
$destination = Join-Path $root 'output'
Export-VawRuntimeInputs -Root $root -Revision (git -C $root rev-parse HEAD) -Destination $destination
$exported = @(Get-ChildItem -LiteralPath $destination -File -Recurse -Force | ForEach-Object {
    [IO.Path]::GetRelativePath($destination,$_.FullName).Replace('\','/')
})
if (Compare-Object $allowed $exported -CaseSensitive) { throw 'Unexpected runtime export.' }
[IO.File]::AppendAllText("$root/docs/guide.md",'dirty')
Assert-PayloadRejected 'runtime source changes'
Add-FixtureInput 'docs/guide.md'
Add-FixtureInput 'docs/.local/notes.md'
Invoke-FixtureGit add -f docs/.local/notes.md
Invoke-FixtureGit commit -qm 'Synthetic misplaced state'
Assert-PayloadRejected 'unexpected runtime input'
'PASS runtime inputs, private exclusions, dirty sources and misplaced state'
