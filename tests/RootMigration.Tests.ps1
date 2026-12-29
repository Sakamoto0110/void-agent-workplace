#Requires -Version 7.5
# Local fixtures only. No fetch from a product, build or registered installation.
param([string]$FixtureChild,[string]$CrashAt,[string]$Operation)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$runtime=Split-Path $PSScriptRoot
$command=Join-Path $runtime 'scripts/workspace-root.ps1'
foreach ($part in 'Transaction','Definition','Authority','FreshSources','Requirements') {
    . (Join-Path $runtime "src/VoidAgent.Composition/$part.ps1")
}
foreach ($part in 'Solutions','Bootstrap','RootHistory','RootMigration') {
    . (Join-Path $runtime "scripts/composition/$part.ps1")
}
$script:rootPaths=@('.gitignore','.gitattributes','workplace.json','composition.json','recipes','README.md','Bootstrap.ps1','.git')
if ($FixtureChild) {
    if ([IO.Path]::GetDirectoryName($FixtureChild) -ine [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($FixtureChild) -notlike 'vaw-root-*') { throw 'Unexpected test host.' }
    $session=Open-RootMigration (Join-Path $FixtureChild 'Example') $Operation
    $plan=Read-RootRecord (Join-Path $session.Run 'plan.json')
    if ($CrashAt -eq 'reverse') {
        Move-RootEntries $session $plan -Reverse -Checkpoint { [Environment]::Exit(73) }
    } else {
        Set-RootPending $session $plan $runtime
        Move-RootEntries $session $plan -Checkpoint { param($name)
            if ($name -eq $CrashAt) { [Environment]::Exit(73) }
        }
    }
    throw 'Missing process interruption.'
}
function Assert-Case($Value,[string]$Reason) { if (!$Value) { throw $Reason } }
function Assert-Decline([scriptblock]$Run,[string]$Pattern) {
    try { $null=& $Run } catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Unexpected acceptance of '$Pattern'."
}
function Initialize-Example([string]$Directory) {
    $null=[IO.Directory]::CreateDirectory($Directory)
    $null=Invoke-RootGit $Directory @('init','-q','-b','main')
    $null=Invoke-RootGit $Directory @('config','user.name','Fixture')
    $null=Invoke-RootGit $Directory @('config','user.email','fixture@example.invalid')
}
$fixture=[IO.Directory]::CreateTempSubdirectory('vaw-root-').FullName
$root=Join-Path $fixture 'Example'
$source="$root.Composition"
try {
    $null=[IO.Directory]::CreateDirectory("$root\.governance\state")
    $private=Join-Path $root '.governance/state/keep.txt'
    [IO.File]::WriteAllText($private,'private test marker')
    $members=@()
    $sources=@()
    $managed=@()
    foreach ($name in 'Alpha','Beta') {
        $dir=Join-Path $root $name
        Initialize-Example $dir
        $url="https://example.invalid/owner/$name.git"
        $null=Invoke-RootGit $dir @('remote','add','origin',$url)
        [IO.File]::WriteAllText("$dir\Example.csproj",'<Project />')
        $null=Invoke-RootGit $dir @('add','Example.csproj')
        $null=Invoke-RootGit $dir @('commit','-qm','Example member')
        $id=$name.ToLowerInvariant()
        $members+=@{profileId=$id; remoteName='origin'}
        $sources+=@{id=$id;folder=$name;repository=$url;commit=(Invoke-RootGit $dir @('rev-parse','HEAD'))}
        $managed+=@{member=$id;source='Example.csproj';folder=$name}
    }
    Initialize-Example $source
    $null=[IO.Directory]::CreateDirectory("$source\recipes")
    $wp=@{schemaVersion=1; id='example';displayName='Example';revision='1';profileRevision='1'
        governance=@{authority=@{}};platformVersion='1.0.0.0';members=$members}
    $recipe=@{schemaVersion=1;name='Example';configurations=@('Debug');requiredFiles=@();managed=$managed;native=@()}
    Write-RootRecord "$source\workplace.json" $wp
    Write-RootRecord "$source\recipes\solution.json" $recipe
    Write-RootRecord "$source\composition.json" @{schemaVersion=1; sources=$sources;dependencies=@();packages=@()
        workplaceSha256=(Get-FileHash "$source\workplace.json").Hash.ToLowerInvariant()
        recipeSha256=(Get-FileHash "$source\recipes\solution.json").Hash.ToLowerInvariant()}
    [IO.File]::WriteAllText("$source\.gitattributes",'* -text')
    [IO.File]::WriteAllText("$source\README.md",'First')
    $null=Invoke-RootGit $source @('add','--','.gitattributes','workplace.json','composition.json','README.md','recipes/solution.json')
    $null=Invoke-RootGit $source @('commit','-qm','First')
    $null=Invoke-RootGit $source @('tag','old')
    $null=Invoke-RootGit $source @('branch','stable')
    [IO.File]::WriteAllText("$source\README.md",'Second')
    $null=Invoke-RootGit $source @('commit','-qam','Second')
    $old=Invoke-RootGit $source @('rev-parse','HEAD')
    $params=@{Root=$root;SourceRevision=$old}
    $review=& $command -Action stage @params
    $request=@{Root=$root;PlanId=$review.PlanId;OperationId=$review.OperationId}
    Assert-Case ($review.State -eq 'staged' -and !(Test-Path "$root\.git")) 'Stage adopted a live root.'
    $foreign="$root\README.md"
    [IO.File]::WriteAllText($foreign,'foreign')
    Assert-Decline { & $command -Action apply @request } 'conflict'
    Assert-Case ([IO.File]::ReadAllText($foreign) -eq 'foreign') 'Collision overwrote data.'
    [IO.File]::Move($foreign,"$fixture\foreign")
    # Interrupt at each boundary before an acknowledgement. A fresh session
    # must locate an entry by identity even after a move without a receipt.
    $op=$review.OperationId
    $plan=Read-RootRecord (Join-Path $review.Recovery 'plan.json')
    foreach ($boundary in $script:rootPaths) {
        $session=Open-RootMigration $root $op
        try {
            Assert-Decline { Open-RootMigration $root $op } 'writer'
            Assert-Decline { Move-RootEntries $session $plan -Checkpoint { param($name)
                if ($name -eq $boundary) { throw 'interrupted' }
            } } 'interrupted'
        } finally { Close-CompositionSession $session }
        $session=Open-RootMigration $root $op
        try {
            Assert-Decline { Move-RootEntries $session $plan -Reverse -Checkpoint { throw 'interrupted' } } 'interrupted'
            Move-RootEntries $session $plan -Reverse
            Assert-RootVacant $root
        } finally { Close-CompositionSession $session }
    }
    $result=& $command -Action apply @request
    Assert-Case ($result.State -eq 'applied') 'Root migration did not commit.'
    $verified=& $command -Action verify @request
    Assert-Case ($verified.State -eq 'verified') 'Root verification failed.'
    Assert-Case ((Invoke-RootGit $root @('rev-parse','HEAD^')) -ceq $old) 'Lost ancestry.'
    Assert-Case ((Invoke-RootGit $root @('rev-parse','old')) -ceq (Invoke-RootGit $root @('rev-parse','stable'))) 'Lost original tag.'
    $null=Invoke-RootGit $root @('add','-f','--','.governance/state/keep.txt')
    Assert-Decline { & $command -Action audit -Root $root } 'index'
    $null=Invoke-RootGit $root @('restore','--staged','--','.governance/state/keep.txt')
    $result=& $command -Action recover @request
    Assert-Case ($result.State -eq 'recovered') 'Root recovery failed.'
    Assert-Case ((& $command -Action recover @request).State -eq 'recovered') 'Repeated recovery failed.'
    Assert-RootVacant $root
    Assert-Case ([IO.File]::ReadAllText($private) -ceq 'private test marker') 'Lost private state.'
    Assert-Case ((Invoke-RootGit $source @('rev-parse','HEAD')) -ceq $old) 'Original changed.'
    $second=& $command -Action stage @params
    $next=@{Root=$root;OperationId=$second.OperationId;PlanId=$second.PlanId}
    foreach ($step in '.git','reverse') {
        & pwsh -NoProfile -File $PSCommandPath -FixtureChild $fixture -CrashAt $step -Operation $second.OperationId
        Assert-Case ($LASTEXITCODE -eq 73) "Missing crash at $step."
        Assert-Decline { Open-CompositionSession $root ([guid]::NewGuid().ToString('D')) } 'pending'
    }
    Assert-Case ((& $command -Action recover @next).State -eq 'recovered') 'Interrupted recovery failed.'
    Assert-RootVacant $root
    # A private path added in a historical commit stays in scope even after removal.
    [IO.File]::WriteAllText("$source\private.txt",'fixture')
    $null=Invoke-RootGit $source @('add','private.txt')
    $null=Invoke-RootGit $source @('commit','-qm','unapproved path')
    $null=Invoke-RootGit $source @('restore','--source=HEAD^','--staged','--worktree','--','private.txt')
    $null=Invoke-RootGit $source @('commit','-qm','withdraw path')
    Assert-Decline { Get-RootHistory $source -Source } 'path|count'
    'Root migration: history, collision, private index, apply and recovery passed.'
} finally {
    if ([IO.Path]::GetDirectoryName($fixture) -ine [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($fixture) -notlike 'vaw-root-*') { throw 'Unexpected fixture directory.' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
