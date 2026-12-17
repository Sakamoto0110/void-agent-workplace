# Seed unrelated, uncommitted work only on the independent standalone fixture.
param([ValidatePattern('^[0-9a-f]{40}$')][string]$ExpectedBase='29174df6b5500aa2a9de04b1c961cf36f03e8858')
$ErrorActionPreference='Stop'
if ($env:USERNAME -cne 'VawLab' -or !(Test-Path 'V:\BuildInputs\lab-sid.txt')) {throw 'Requires the lab identity'}
. 'V:\BuildInputs\Registrations\Require-Lab.ps1'
Set-Location -LiteralPath V:\StandaloneProject
if ((git rev-parse HEAD) -ne $ExpectedBase -or
    (git diff --name-only) -or (Test-Path 'owner-pending.txt')) {throw 'Unexpected source state'}
[IO.File]::AppendAllText('V:\StandaloneProject\Program.cs',[Environment]::NewLine+'// Local work outside the release.'+[Environment]::NewLine)
[IO.File]::WriteAllText('V:\StandaloneProject\owner-pending.txt','Untracked work outside the release.')
git --no-optional-locks status --short -- Program.cs owner-pending.txt
