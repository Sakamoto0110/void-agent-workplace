$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('vaw-worktree-links-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $fixture "owner's game"
$originalHome = $env:CODEX_HOME
$env:CODEX_HOME = Join-Path $fixture '.codex'

function Invoke-FixtureGit([string[]]$Arguments) {
    $result = & git -C $repo @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git failed: $Arguments" }
    $result
}
function Run([string]$Action, [string]$Path = $repo, [switch]$ExpectError) {
    $result = & pwsh -NoProfile -File (Join-Path $root 'vaw.ps1') worktree-links $Action -RepositoryPath $Path
    if (($LASTEXITCODE -ne 0) -ne $ExpectError.IsPresent) { throw "Unexpected result for $Action at $Path : $result" }
    ($result -join "`n") | ConvertFrom-Json
}
function Assert([bool]$Condition, [string]$Message) { if (!$Condition) { throw $Message } }

try {
    [IO.Directory]::CreateDirectory($repo) | Out-Null
    Invoke-FixtureGit @('init','-q','-b','main')
    Invoke-FixtureGit @('-c','user.name=Fixture','-c','user.email=fixture@example.invalid','-c','commit.gpgSign=false','commit','--allow-empty','-qm','Base')
    $codex = Join-Path $env:CODEX_HOME "worktrees/first test/game"
    Invoke-FixtureGit @('worktree','add','--detach','-q',$codex)
    $refs = @(Invoke-FixtureGit @('show-ref'))
    $base = Invoke-FixtureGit @('rev-parse','HEAD')
    $before = Run 'status'
    Assert ($before.worktrees[0].state -eq 'missing' -and !(Test-Path -LiteralPath (Join-Path $repo 'worktrees'))) 'Status changed the checkout.'
    $enabled = Run 'enable'
    $link = Join-Path $repo 'worktrees/codex/first test'
    Assert ($enabled.postCheckout -eq 'enabled' -and (Test-Path -LiteralPath (Join-Path $link '.git'))) 'Existing Codex checkout was not linked.'
    Assert (!(Compare-Object $refs @(Invoke-FixtureGit @('show-ref')))) 'Enabling changed the refs.'
    [IO.File]::WriteAllText((Join-Path $codex 'draft.txt'),'first edit')
    Assert ([IO.File]::ReadAllText((Join-Path $link 'draft.txt')) -ceq 'first edit') 'Original edits were not visible through the link.'
    [IO.File]::WriteAllText((Join-Path $link 'draft.txt'),'second edit')
    Assert ([IO.File]::ReadAllText((Join-Path $codex 'draft.txt')) -ceq 'second edit') 'Link edits were not visible in the original.'
    $hook = Join-Path $repo '.git/hooks/post-checkout'
    $originalHook = [IO.File]::ReadAllText($hook)
    Run 'enable' $codex | Out-Null
    Assert ([IO.File]::ReadAllText($hook) -ceq $originalHook) 'Repeated enable changed the hook.'
    $profiles = [IO.Directory]::CreateDirectory((Join-Path $fixture 'profiles')).FullName
    $profile = Join-Path $profiles 'local-project'
    Copy-Item -LiteralPath (Join-Path $root 'profiles/local-project') -Destination $profile -Recurse
    $compositionPath = Join-Path $profile 'composition.json'
    $composition = Get-Content -Raw -LiteralPath $compositionPath | ConvertFrom-Json -AsHashtable
    $composition.capabilities += @{id='worktree-links';version='1'}
    $composition | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $compositionPath
    Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
    foreach ($adapter in 'codex','claude') {
        $package = Join-Path $fixture "packages/$adapter"
        Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $profile 'profile.json') -Adapter $adapter -DestinationRoot $package | Out-Null
        $result = & pwsh -NoProfile -File (Join-Path $package 'project-binding/vaw.ps1') worktree-links enable -RepositoryPath $repo
        Assert ($LASTEXITCODE -eq 0 -and (($result | ConvertFrom-Json).postCheckout -eq 'enabled')) "The $adapter package did not recognize the installed hook."
    }
    Assert (@(Get-Content -LiteralPath (Join-Path $repo '.git/info/exclude') | Where-Object { $_ -ceq '/worktrees/' }).Count -eq 1) 'Expected one local ignore rule.'
    $claude = Join-Path $repo '.claude/worktrees/visual'
    Invoke-FixtureGit @('worktree','add','-q','-b','feat/visual',$claude)
    $second = Join-Path $env:CODEX_HOME "worktrees/second/game"
    Invoke-FixtureGit @('worktree','add','--detach','-q',$second)
    foreach ($relative in 'worktrees/claude/visual','worktrees/codex/second') {
        Assert (Test-Path -LiteralPath (Join-Path $repo "$relative/.git")) "Automatic checkout hook missed '$relative'."
    }
    $native = Join-Path $repo 'worktrees/codex/native'
    Invoke-FixtureGit @('worktree','add','--detach','-q',$native)
    Assert (@((Run 'status').worktrees | Where-Object state -eq 'in_project').Count -eq 1) 'A project-local worktree was not recognized.'
    Assert (!(Invoke-FixtureGit @('status','--porcelain','--','worktrees'))) 'The worktrees directory leaked into status.'
    Run 'disable' | Out-Null
    Assert (!(Test-Path -LiteralPath $hook) -and (Test-Path -LiteralPath (Join-Path $codex 'draft.txt'))) 'Disable did not preserve the original checkout.'
    $foreignHook = "#!/bin/sh`n# user hook`n"
    [IO.File]::WriteAllText($hook,$foreignHook)
    Assert ((Run 'enable' -ExpectError).message -match 'custom') 'An existing hook should be preserved.'
    Assert ([IO.File]::ReadAllText($hook) -ceq $foreignHook) 'A foreign hook was modified.'
    $occupied = Join-Path $repo 'worktrees/codex/collision'
    [IO.Directory]::CreateDirectory($occupied) | Out-Null
    [IO.File]::WriteAllText((Join-Path $occupied 'keep.txt'),'keep')
    Invoke-FixtureGit @('worktree','add','--detach','-q',(Join-Path $env:CODEX_HOME 'worktrees/collision/game'))
    Assert ((Run 'sync' -ExpectError).message -match 'occupied') 'A conflicting directory should be reported.'
    Assert ([IO.File]::ReadAllText((Join-Path $occupied 'keep.txt')) -ceq 'keep') 'A conflicting directory was modified.'
    Assert ((Invoke-FixtureGit @('rev-parse','main')) -ceq $base) 'The integration branch moved.'
    Write-Output "PASS: automatic Codex and Claude links, live edits, native layouts, retry and conflict handling. Fixture: $fixture"
} finally {
    [Environment]::SetEnvironmentVariable('CODEX_HOME',$originalHome)
}
