$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$fixture = Join-Path $source ('.local/tests/local-activation/' + [Guid]::NewGuid().ToString('N'))
$vaw = Join-Path $fixture 'infrastructure'
$workspace = Join-Path $fixture 'Workspace A'
$project = Join-Path $fixture 'Standalone A [test]'
$relocated = Join-Path $fixture 'Standalone B'
$governance = Join-Path $workspace '.governance'
$count = 0

function Assert([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:count++
}
function Invoke-FixtureGit([string]$Path, [string[]]$Arguments, [int]$ExpectedExit = 0) {
    $PSNativeCommandUseErrorActionPreference = $false
    $result = & git --no-optional-locks -C $Path @Arguments
    if ($LASTEXITCODE -ne $ExpectedExit) { throw "Git $($Arguments -join ' ') in '$Path' returned $LASTEXITCODE." }
    $result
}
function Invoke-FixtureActivation([string]$Script, [string[]]$Arguments, [int]$ExpectedExit = 0) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $Script @Arguments)
    Assert ($LASTEXITCODE -eq $ExpectedExit) "Unexpected exit from '$Script': $($output -join ' ')"
    ($output | Where-Object { $_ -notlike 'What if:*' }) -join [Environment]::NewLine | ConvertFrom-Json -AsHashtable
}
function Assert-Excluded([string]$Repository,[string]$RelativePath) {
    Invoke-FixtureGit $Repository @('check-ignore','-q','--',$RelativePath) | Out-Null
    Assert (@(Invoke-FixtureGit $Repository @('--literal-pathspecs','ls-files','--',$RelativePath)).Count -eq 0) "Tracked local data: '$RelativePath'."
}
foreach ($directory in $vaw,$project,$governance,(Join-Path $vaw 'scripts')) {
    [IO.Directory]::CreateDirectory($directory) | Out-Null
}
Copy-Item -LiteralPath @((Join-Path $source 'Activate.ps1'),(Join-Path $source 'vaw.ps1')) -Destination $vaw
Copy-Item -LiteralPath (Join-Path $source 'src') -Destination (Join-Path $vaw 'src') -Recurse
Copy-Item -LiteralPath (Join-Path $source 'scripts/activation.ps1') -Destination (Join-Path $vaw 'scripts')
$entry = Join-Path $vaw 'Activate.ps1'
$command = Join-Path $vaw 'vaw.ps1'
$indexPath = Join-Path $vaw '.local/activations.json'
$recordPath = Join-Path $project '.governance/.local/activation.json'

foreach ($repository in $vaw,$project,$governance) { Invoke-FixtureGit $repository @('init','--quiet') }
$opts = @('-Type','Project','-Root',$project,'-ActivationId','example-project','-RegisterOnly')
Invoke-FixtureActivation $entry ($opts + '-ResolveOnly') | Out-Null
Invoke-FixtureActivation $entry ($opts + '-WhatIf') | Out-Null
Assert (!(Test-Path -LiteralPath $indexPath) -and !(Test-Path -LiteralPath $recordPath)) 'Preview wrote an activation record.'
$created = Invoke-FixtureActivation $entry $opts
Assert ($created.activation.activationPath -eq $recordPath -and $created.activation.indexPath -eq $indexPath) 'Activation did not record both locations.'
Assert ($created.resolution.id -eq 'example-project' -and $created.resolution.root -eq $project) 'Explicit activation did not automatically resolve its target.'
Assert-Excluded $vaw '.local/activations.json'
Assert-Excluded $project '.governance/.local/activation.json'
$exclude = Get-Content -LiteralPath (Join-Path $project '.git/info/exclude') -Raw
Assert ($exclude -match '(?m)^/\.governance/\.local/\r?$' -and !$exclude.Contains($fixture)) 'Privacy rule stored an absolute machine path.'

$workspaceRecord = Join-Path $governance '.local/activation.json'
[IO.Directory]::CreateDirectory((Split-Path -Parent $workspaceRecord)) | Out-Null
@{infrastructureRoot=$vaw; workplacePath=$workspace; packages=@('fixture-selected')} |
    ConvertTo-Json | Set-Content -LiteralPath $workspaceRecord
$oldHash = (Get-FileHash $workspaceRecord).Hash
$workspaceOpts = @('-Type','Workspace','-Root',$workspace,'-ActivationId','example-workspace')
Invoke-FixtureActivation $entry $workspaceOpts | Out-Null
Assert ((Get-FileHash $workspaceRecord).Hash -ceq $oldHash) 'Registering a workspace rewrote its qualified selector.'
Assert-Excluded $governance '.local/activation.json'
$listed = Invoke-FixtureActivation $command @('activation','list')
Assert ($listed.activations.Count -eq 2) 'The index did not retain both activations.'
Push-Location -LiteralPath $fixture
try {
    $resolved = Invoke-FixtureActivation $command @('activation','resolve','example-project')
    Assert ($resolved.root -eq $project -and $resolved.infrastructureRoot -eq $vaw -and !$resolved.installedSelection) 'Project lookup depended on the working directory.'
    $resolved = Invoke-FixtureActivation $command @('activation','resolve','example-workspace')
    Assert ($resolved.root -eq $workspace -and $resolved.installedSelection) 'Workspace lookup did not reuse the qualified record.'
} finally { Pop-Location }

$binder = Join-Path $fixture 'package/project-binding'
$bundledScripts = Join-Path $binder 'scripts'
$bundledRuntime = Join-Path $bundledScripts 'runtime'
[IO.Directory]::CreateDirectory($bundledRuntime) | Out-Null
Copy-Item -LiteralPath $command -Destination (Join-Path $binder 'vaw.ps1')
Copy-Item -LiteralPath (Join-Path $source 'scripts/activation.ps1') -Destination $bundledScripts
Copy-Item -LiteralPath (Join-Path $source 'src') -Destination (Join-Path $bundledRuntime 'src') -Recurse
@{sourceRoot=$vaw} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $binder 'runtime.json')
$fromPackage = Invoke-FixtureActivation (Join-Path $binder 'vaw.ps1') @('activation','resolve','EXAMPLE-PROJECT')
Assert ($fromPackage.root -eq $project -and $fromPackage.infrastructureRoot -eq $vaw) 'The installed route did not follow its local VAW root.'

$initialHash = (Get-FileHash $indexPath).Hash
$again = Invoke-FixtureActivation $entry @('-Type','Project','-Root',$project,'-RegisterOnly')
Assert ($again.resolution.id -ceq 'example-project' -and (Get-FileHash $indexPath).Hash -ceq $initialHash) 'Implicit activation did not preserve the existing explicit ID.'
$duplicate = Invoke-FixtureActivation $entry @('-Type','Project','-Root',$project,'-ActivationId','unrelated-alias') 1
Assert ($duplicate.message -match 'already registered') 'A project acquired an accidental alias.'

$paths = @($project,$relocated) | ForEach-Object { [IO.Path]::GetFullPath($_) }
Assert (@($paths | Where-Object { [IO.Path]::GetDirectoryName($_) -ne $fixture }).Count -eq 0) 'Unsafe relocation fixture paths.'
Move-Item -LiteralPath $paths[0] -Destination $paths[1]
$stale = Invoke-FixtureActivation $command @('activation','resolve','example-project') 4
Assert ($stale.status -ceq 'activation_missing') 'A moved project was resolved through a stale path.'
Invoke-FixtureActivation $entry @('-Type','Project','-Root',$relocated,'-Relocate','-RegisterOnly') | Out-Null
$resolved = Invoke-FixtureActivation $command @('activation','resolve','example-project')
Assert ($resolved.root -eq $relocated) 'Explicit relocation did not update both directions.'
Invoke-FixtureGit $relocated @('add','-f','--','.governance/.local/activation.json')
$tracked = Invoke-FixtureActivation $entry @('-Type','Project','-Root',$relocated,'-ActivationId','example-project') 1
Assert ($tracked.message -match 'is tracked') 'A force-added activation file was accepted.'
Invoke-FixtureGit $relocated @('rm','--cached','-f','--','.governance/.local/activation.json') | Out-Null
Assert-Excluded $relocated '.governance/.local/activation.json'

$unboundWorkspace = Join-Path $fixture 'Workspace B'
$unboundGovernance = Join-Path $unboundWorkspace '.governance'
[IO.Directory]::CreateDirectory($unboundWorkspace) | Out-Null
$implicit = Invoke-FixtureActivation $entry @('-Type','Workspace','-Root',$unboundWorkspace)
Assert ($implicit.activation.id -ceq 'workspace-b' -and $implicit.resolution.status -ceq 'resolved') 'Workspace did not resolve the implicit ID.'
Invoke-FixtureGit $unboundGovernance @('init','--quiet')
Assert-Excluded $unboundGovernance '.local/activation.json'
$namesake = Join-Path $fixture 'Other/Workspace B'
[IO.Directory]::CreateDirectory($namesake) | Out-Null
$collision = Invoke-FixtureActivation $entry @('-Type','Workspace','-Root',$namesake) 1
Assert ($collision.message -match 'workspace-b.*already registered' -and !(Test-Path -LiteralPath (Join-Path $namesake '.governance/.local/activation.json'))) 'A same-name workspace took over the implicit ID.'
$override = Invoke-FixtureActivation $entry @('-Type','Workspace','-Root',$namesake,'-ActivationId','alternate-workspace')
Assert ($override.resolution.id -ceq 'alternate-workspace') 'An explicit ID did not disambiguate the workspace.'
Assert (!(Test-Path -LiteralPath (Join-Path $vaw '.local/installation.json'))) 'Registering a locator changed the active-installation selector.'

Write-Output "PASS: $count local activation assertions. Evidence: $fixture"
