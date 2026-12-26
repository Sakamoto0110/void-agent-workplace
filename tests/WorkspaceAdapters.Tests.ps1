# Windows junctions and actual CLI processes. No machine registrations or installed packages are used.
param([switch]$WithCleanup, [switch]$PreflightOnly)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
if (!$IsWindows) { Write-Output 'SKIP workspace adapter transitions require Windows junctions.'; return }

$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $PSScriptRoot 'fixtures/Workplace.ps1')
. (Join-Path $PSScriptRoot 'fixtures/HeldOperations.ps1')
$script:assertions = 0
function Assert([bool]$Condition, [string]$Message) {
    $script:assertions++
    if (!$Condition) { throw $Message }
}
function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function FixtureGit([string]$Directory, [string[]]$Arguments) {
    $result = & git -C $Directory -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgSign=false @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Fixture git $Arguments failed: $result" }
    $result
}
function Invoke-Adapters([string[]]$Options, [int]$Code = 0) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $command update -Id sample -AdaptersOnly @Options) -join "`n"
    $exitCode = $LASTEXITCODE
    # -1 is used for refusals that may surface as a blocked plan or a rejected operation.
    Assert (($Code -eq -1 -and $exitCode -in 1,7,11) -or $exitCode -eq $Code) "Unexpected exit $exitCode for $Options. $output"
    $result = $output | ConvertFrom-Json -AsHashtable -Depth 64
    if ($Code -eq -1) { Assert ($result.status -notin 'prepared','applied','rolled_back','recovered') "Unexpected success for $Options." }
    return $result
}
function Get-Target([string]$Path) {
    $entry = Get-Item -LiteralPath $Path -Force
    Assert ($entry.LinkType -ceq 'Junction') "Expected junction at $Path."
    [IO.Path]::GetFullPath($entry.LinkTarget)
}
function Assert-Selection([string]$Generation, [string]$ActivationHash) {
    Assert ((Hash $activation) -ceq $ActivationHash) 'The selected activation did not match the expected bytes.'
    $selection = Read-Json $activation
    Assert ($selection.packages.Count -eq 8 -and $selection.artifactEdition -ceq [IO.Path]::GetFileName($Generation)) 'The edition or package count changed unexpectedly.'
    foreach ($link in $links) {
        $expected = Join-Path $Generation $link.relative
        Assert ((Get-Target $link.path) -eq $expected -and $expected -in $selection.packages) "Unexpected native exposure for $($link.path)."
    }
    foreach ($path in $pins.Keys) { Assert ((Hash $path) -ceq $pins[$path]) "Transition touched a protected input at $path." }
}

function Assert-Retirement([string]$Package, [bool]$Historical) {
    $manifest = Read-Json (Join-Path $Package 'void-package.json')
    $retired = @($manifest.capabilities | Where-Object id -CEQ 'workspace-deployment')
    Assert ($retired.Count -eq [int]$Historical -and (!$Historical -or $retired[0].version -ceq '1')) "Wrong legacy capability in $Package."
    Assert (@($manifest.skills -ceq 'void-workspace-deployment').Count -eq [int]$Historical) "Wrong legacy skill in $Package."
    Assert (@($manifest.contracts -ceq 'void.workspace-deployment/1').Count -eq [int]$Historical) "Wrong legacy contract in $Package."
    Assert ((Test-Path -LiteralPath (Join-Path $Package 'void-workspace-deployment')) -eq $Historical) "Wrong legacy skill directory in $Package."
    $cleanup=$WithCleanup -and $Historical
    $artifacts=$WithCleanup -and !$Historical
    foreach ($choice in @(
        @{id='workspace-cleanup';version='2';selected=$cleanup;contracts=@('void.workspace-cleanup/1','void.workspace-cleanup/2')}
        @{id='build-artifacts';version='1';selected=$artifacts;contracts=@('void.build-artifacts/1')}
    )) {
        $selected=@($manifest.capabilities | Where-Object id -CEQ $choice.id)
        Assert ($selected.Count -eq [int]$choice.selected -and (!$choice.selected -or $selected[0].version -ceq $choice.version)) "Wrong $($choice.id) selection in $Package."
        Assert (@($manifest.skills -ceq "void-$($choice.id)").Count -eq [int]$choice.selected) "Wrong $($choice.id) skill in $Package."
        Assert ((Test-Path -LiteralPath (Join-Path $Package "void-$($choice.id)/SKILL.md")) -eq $choice.selected) "Wrong $($choice.id) exposure in $Package."
        foreach ($contract in $choice.contracts) {
            Assert (@($manifest.contracts -ceq $contract).Count -eq [int]$choice.selected) "Wrong $contract selection in $Package."
        }
    }
    Assert (@($manifest.contracts -ceq 'void.validation-workspace/1').Count -eq 1) "Missing shared validation contract in $Package."
    $profile = Join-Path $Package "project-binding/scripts/runtime/profiles/$($manifest.profileId)/composition.json"
    Assert ((Hash $profile) -ceq (Hash (Join-Path $profiles "$($manifest.profileId)/composition.json"))) 'The pinned profile was rewritten.'
}

# Validate selection changes independently of the eight-package fixture.
& {
    . (Join-Path $source 'src/VoidAgent.Activation/AdapterTransition.ps1')
    $entry = @{capabilities=@(@{id='workspace-deployment';version='1'})
        skills=@('void-workspace-deployment'); contracts=@('void.workspace-deployment/1')}
    $one = Get-AdapterRetirement $entry 'alpha/codex'
    foreach ($review in @(@{retirements=@()},@{retirements=@($one)})) {
        $plan = $review | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable
        Assert-AdapterRetirements $review $plan
        $plan.retirements = if ($review.retirements.Count) { $null } else { @($one) }
        $rejected=$false
        try { Assert-AdapterRetirements $review $plan } catch { $rejected=$_.Exception.Message -like '*retirements changed*' }
        Assert $rejected 'A different retirement list was accepted.'
    }
    foreach ($field in 'capabilities','skills','contracts','version') {
        $invalid = $entry | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable
        if ($field -eq 'version') { $invalid.capabilities[0].version='2' } else { $invalid[$field]=@() }
        $rejected=$false
        try { Get-AdapterRetirement $invalid 'alpha/codex' } catch { $rejected=$_.Exception.Message -like 'Incomplete or unsupported*' }
        Assert $rejected "Invalid legacy selection accepted for $field."
    }

    $workplace=[ordered]@{id='quartet';revision='1'}
    $other=[ordered]@{id='validation-workspace';version='1'}
    $plain=@{capabilities=@($other);skills=@('void-validation-workspace');contracts=@('void.validation-workspace/1');workplace=$workplace}
    $cleanup=@{capabilities=@($other,[ordered]@{id='workspace-cleanup';version='2'})
        skills=@('void-validation-workspace','void-workspace-cleanup')
        contracts=@('void.validation-workspace/1','void.workspace-cleanup/1','void.workspace-cleanup/2');workplace=$workplace}
    $current=@{capabilities=@($other,[ordered]@{id='build-artifacts';version='1'})
        skills=@('void-build-artifacts','void-validation-workspace')
        contracts=@('void.build-artifacts/1','void.validation-workspace/1');workplace=$workplace}
    $key='alpha/codex'
    $change=Get-AdapterReplacement $cleanup $key
    Assert ($change.from.capability -ceq 'workspace-cleanup/2' -and $change.to.capability -ceq 'build-artifacts/1' -and
        !(Get-AdapterReplacement $plain $key) -and !(Get-AdapterReplacement $current $key)) 'Unexpected artifact replacement.'
    Assert-AdapterManifestChange $plain $plain $key
    Assert-AdapterManifestChange $current $current $key
    Assert-AdapterManifestChange $cleanup $current $key
    foreach ($field in 'capabilities','skills','contracts','version','duplicate','mixed','missingV1','missingV2','validation') {
        $invalid=$cleanup | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable
        switch ($field) {
            'version' { $invalid.capabilities[1].version='1' }
            'duplicate' { $invalid.skills+='void-workspace-cleanup' }
            'mixed' { $invalid.capabilities+=$current.capabilities[1] }
            'missingV1' { $invalid.contracts=@($invalid.contracts -cne 'void.workspace-cleanup/1') }
            'missingV2' { $invalid.contracts=@($invalid.contracts -cne 'void.workspace-cleanup/2') }
            'validation' { $invalid.contracts=@($invalid.contracts -cne 'void.validation-workspace/1') }
            default { $invalid[$field]=@() }
        }
        $rejected=$false
        try { Get-AdapterReplacement $invalid $key } catch { $rejected=$_.Exception.Message -like 'Incomplete or unsupported*' }
        Assert $rejected "Invalid cleanup selection accepted for $field."
    }
    $combined=$cleanup.Clone()
    foreach ($field in 'capabilities','skills','contracts') { $combined[$field]+=$entry[$field] }
    $snapshot=@{retirements=@($one);replacements=@($change)}
    $modern=$snapshot | ConvertTo-Json -Depth 8 | ConvertFrom-Json -AsHashtable
    $intermediate=@{retirements=@($one)}
    foreach ($rollback in $false,$true) {
        $rules=Get-AdapterChangeRules $snapshot $modern -Rollback:$rollback
        Assert-AdapterManifestChange $combined $current $key @rules
    }
    $initialRules=Get-AdapterChangeRules $snapshot @{} -Rollback
    $previousRules=Get-AdapterChangeRules $snapshot $intermediate -Rollback
    Assert-AdapterManifestChange $combined $combined $key @initialRules
    Assert-AdapterManifestChange $combined $cleanup $key @previousRules
    foreach ($invalid in @(
        @{before=$plain;after=$current;rules=@{}}
        @{before=$cleanup;after=$plain;rules=@{}}
        @{before=$combined;after=$cleanup;rules=@{}}
        @{before=$combined;after=$current;rules=$previousRules}
        @{before=$combined;after=$cleanup;rules=$initialRules}
    )) {
        $rules=$invalid.rules
        $rejected=$false
        try { Assert-AdapterManifestChange $invalid.before $invalid.after $key @rules }
        catch { $rejected=$_.Exception.Message -like 'Adapter-only replacement*' }
        Assert $rejected 'An unreviewed selection change was accepted.'
    }
    $modern.replacements[0].to.contracts=@('void.workspace-cleanup/1')
    foreach ($invalid in @($intermediate,$modern,@{retirements=@($one);replacements=@()})) {
        $rejected=$false
        try { Get-AdapterChangeRules $snapshot $invalid } catch { $rejected=$_.Exception.Message -like '*replacements changed*' }
        Assert $rejected 'Apply accepted a missing or altered replacement.'
    }
}
& {
    . (Join-Path $source 'apps/Vaw.Setup/Support/setup-update.ps1')
    function Get-VoidAgentRequiredProjectCapabilities { @() }
    function Get-SetupRetirementCatalog { @{capabilities=@(@{id='workspace-cleanup'})} }
    function Get-SetupCatalog { $foundation }
    $foundation=@{capabilities=@(@{id='build-artifacts';version='1';state='available';reason=''})}
    $receipt=@{capabilities=@(@{id='workspace-cleanup';version='2';selected=$false})}
    $request=@{}
    $review=@{removed=@();changed=@();retained=@();added=@()}
    $result=@(Get-SetupUpdateChoices $receipt $foundation $review)
    Assert (!$result.Count -and !$review.added.Count) 'A retired capability turned a standalone opt-out into an opt-in.'
    $receipt.capabilities[0].selected=$true
    $result=@(Get-SetupUpdateChoices $receipt $foundation $review)
    Assert ($result.Count -eq 1 -and $result[0] -ceq 'build-artifacts' -and
        $review.removed[0].id -ceq 'workspace-cleanup') 'Missing standalone artifact selection review.'
}
if ($PreflightOnly) { Write-Output "PASS: $script:assertions adapter selection and historical rollback assertions."; return }

# Only the disposable Git checkout gets these synchronization points. The test parent kills
# the child after a durable write, so neither catch nor finally can restore the preimage.
function Add-TestBarriers([string]$Path) {
    $code = [IO.File]::ReadAllText($Path)
    foreach ($token in 'native link','activation') {
        $marker = "# After $token switch"
        Assert (($code.Split($marker, [StringSplitOptions]::None)).Count -eq 2) "Missing or ambiguous test marker $marker."
        $barrier = @'
if ($env:VAW_TEST_BARRIER -ceq '__TOKEN__') {
    $env:VAW_TEST_COUNT = 1 + [int]$env:VAW_TEST_COUNT
    if ([int]$env:VAW_TEST_COUNT -eq [int]$env:VAW_TEST_LIMIT) {
        [IO.File]::WriteAllText($env:VAW_TEST_SIGNAL + '.tmp', [string]$PID)
        [IO.File]::Move($env:VAW_TEST_SIGNAL + '.tmp', $env:VAW_TEST_SIGNAL)
        Start-Sleep -Seconds 120
        throw 'Fixture barrier timed out.'
    }
}
'@
        $code = $code.Replace($marker, $barrier.Replace('__TOKEN__',$token))
    }
    [IO.File]::WriteAllText($Path, $code)
}
function Stop-AtBarrier([string]$Operation, [string]$Point) {
    $signal = Join-Path $fixture ([Guid]::NewGuid().ToString('N'))
    $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.Environment['VAW_TEST_BARRIER'] = $Point
    $start.Environment['VAW_TEST_COUNT'] = '0'
    $start.Environment['VAW_TEST_LIMIT'] = if ($Point -eq 'native link') { '3' } else { '1' }
    $start.Environment['VAW_TEST_SIGNAL'] = $signal
    foreach ($arg in '-NoProfile','-NonInteractive','-File',$command,'update','-Id','sample','-AdaptersOnly',$Operation,'-PlanId',$planId) {
        $start.ArgumentList.Add($arg)
    }
    $child = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $child.StandardOutput.ReadToEndAsync()
        $stderr = $child.StandardError.ReadToEndAsync()
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while (!(Test-Path -LiteralPath $signal)) {
            if ($child.HasExited) { throw "Exited before $Operation $Point. $($stdout.Result) $($stderr.Result)" }
            if ($timer.Elapsed.TotalSeconds -gt 180) { throw "Timeout waiting for $Operation $Point." }
            Start-Sleep -Milliseconds 50
        }
        Assert ([IO.File]::ReadAllText($signal) -ceq [string]$child.Id) 'Unexpected process reached the fixture barrier.'
        $child.Kill($true)
        $child.WaitForExit()
    } finally {
        if (!$child.HasExited) { $child.Kill($true); $child.WaitForExit() }
        $child.Dispose()
    }
}

$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
$fixture = Join-Path $temp ('VAW-adapters-' + [Guid]::NewGuid().ToString('N'))
$saved = @{ LOCALAPPDATA=$env:LOCALAPPDATA; APPDATA=$env:APPDATA; VAW_SETUP_SETTINGS_DIR=$env:VAW_SETUP_SETTINGS_DIR }
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $vaw = Join-Path $fixture 'vaw'
    $folder = Join-Path $fixture 'workspace'
    $gov = Join-Path $folder '.governance'
    $env:LOCALAPPDATA = Join-Path $fixture 'local'
    $env:APPDATA = Join-Path $fixture 'roaming'
    $env:VAW_SETUP_SETTINGS_DIR = Join-Path $fixture 'settings'
    $profiles = Join-Path $gov 'profiles'
    $workplaces = Join-Path $gov 'workplaces'
    $sampleProfile = Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample'
    New-Item -ItemType Directory -Path $vaw,$profiles,$workplaces,$env:LOCALAPPDATA,$env:APPDATA | Out-Null
    foreach ($item in 'src','schemas','contracts','capabilities','examples','scripts','adapters','Activate.ps1','vaw.ps1','version.json') {
        Copy-Item -LiteralPath (Join-Path $source $item) -Destination $vaw -Recurse
    }
    $command = Join-Path $vaw 'vaw.ps1'
    $platformVersion = [string](Read-Json (Join-Path $vaw 'version.json')).version
    Set-Content -LiteralPath (Join-Path $vaw '.gitignore') -Value '/.local/','/installations/','/registry/','/profiles/','/recovery/'
    FixtureGit $vaw @('init','--quiet','--initial-branch=main') | Out-Null
    FixtureGit $vaw @('add','-A') | Out-Null
    FixtureGit $vaw @('commit','--quiet','-m','Fixture platform') | Out-Null
    $previous = FixtureGit $vaw @('rev-parse','HEAD')
    FixtureGit $gov @('init','--quiet') | Out-Null
    $members = @('alpha','beta','gamma','delta')
    foreach ($member in $members) {
        New-MemberProfile $member
        $compositionPath = Join-Path $profiles "$member/composition.json"
        $composition = Read-Json $compositionPath
        if ($WithCleanup) { $composition.capabilities += [ordered]@{id='workspace-cleanup';version='2'} }
        $composition.capabilities += [ordered]@{id='workspace-deployment';version='1'}
        Write-Json $composition $compositionPath
        $repo = New-MemberRepository $folder "Repo-$member" $member
        $identity = Join-Path $repo '.governance'
        New-Item -ItemType Directory -Path $identity | Out-Null
        Write-Json @{schemaVersion=1;id=$member;profileId=$member;infrastructureRoot=$vaw} (Join-Path $identity 'profile.json')
        Set-Content -LiteralPath (Join-Path $repo '.gitignore') -Value '/.agents/','/.claude/','/.governance/'
    }
    Copy-Item -LiteralPath $profiles -Destination (Join-Path $vaw 'profiles') -Recurse
    New-Workplace 'quartet' $members
    $bindings = Join-Path $vaw 'registry/bindings/quartet.json'
    $mirror = Use-Registry 'mirror'
    $original = Join-Path $vaw 'installations/deployments/initial'
    New-Item -ItemType Directory -Path (Split-Path -Parent $bindings) | Out-Null
    $bound = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $vaw 'scripts/bind-workplace.ps1') `
        -WorkplacePath $folder -WorkplaceId quartet -WorkplaceRevision 1 -BindingsPath $bindings -ProfilesPath $profiles `
        -WorkplacesPath $workplaces -Adapter 'codex,claude' -DestinationTemplate "$original\packages\{profile}\{agent}") -join "`n" | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $bound.status -ceq 'bound' -and $bound.packages.Count -eq 8) "Binding failed: $($bound | ConvertTo-Json -Depth 8 -Compress)"
    $companion = Join-Path (Split-Path -Parent $bindings) 'workplace-bindings.json'
    $second = Join-Path (Split-Path -Parent $mirror) 'workplace-bindings.json'
    Copy-Item -LiteralPath $bindings -Destination $mirror
    Copy-Item -LiteralPath $companion -Destination $second
    # The passive mirror has an older pin. Neither registry should be rewritten.
    $passive = Read-Json $second
    $passive.workplaceBindings[0].workplaceRevision = '0'
    Write-Json $passive $second
    $unmanaged = Join-Path $folder '.agents/skills'
    New-Item -ItemType Directory -Path $unmanaged -Force | Out-Null
    $rootSkill = Join-Path $unmanaged 'unmanaged.txt'
    [IO.File]::WriteAllText($rootSkill, 'independent')
    $extraDefinition = Join-Path $workplaces 'quartet/private-notes.txt'
    [IO.File]::WriteAllText($extraDefinition, 'consumer-only')
    $files = [ordered]@{}
    $links = foreach ($package in $bound.packages) {
        # Only the synthetic preimage exposes the retired skill. Current materialization
        # omits it even when the original private composition still names it.
        Assert-Retirement $package.destination $false
        $path = Join-Path $package.destination 'void-package.json'
        $legacy = Read-Json $path
        if ($WithCleanup) {
            $artifact=$legacy.capabilities | Where-Object id -CEQ 'build-artifacts'
            $artifact.id='workspace-cleanup'
            $artifact.version='2'
            $legacy.skills=@((@($legacy.skills -cne 'void-build-artifacts') + 'void-workspace-cleanup') | Sort-Object)
            $legacy.contracts=@((@($legacy.contracts -cne 'void.build-artifacts/1') + 'void.workspace-cleanup/1' + 'void.workspace-cleanup/2') | Sort-Object)
            $oldSkill=Join-Path $package.destination 'void-build-artifacts'
            Assert ([IO.Path]::GetFullPath($oldSkill).StartsWith("$original\packages\",[StringComparison]::OrdinalIgnoreCase)) 'Expected a disposable fixture package.'
            Rename-Item -LiteralPath $oldSkill -NewName 'void-workspace-cleanup'
            Set-Content -LiteralPath (Join-Path $package.destination 'void-workspace-cleanup/SKILL.md') -Value '---','name: void-workspace-cleanup','description: Historical fixture.','---'
        }
        $legacy.capabilities += [ordered]@{id='workspace-deployment';version='1'}
        $legacy.skills = @(($legacy.skills + 'void-workspace-deployment') | Sort-Object)
        $legacy.contracts = @(($legacy.contracts + 'void.workspace-deployment/1') | Sort-Object)
        Write-Json $legacy $path
        $skill = Join-Path $package.destination 'void-workspace-deployment'
        New-Item -ItemType Directory -Path $skill | Out-Null
        Set-Content -LiteralPath (Join-Path $skill 'SKILL.md') -Value '---','name: void-workspace-deployment','description: Historical fixture.','---'
        $native = if ($package.agent -ceq 'codex') { '.agents' } else { '.claude' }
        $path = Join-Path $folder "Repo-$($package.profileId)/$native/skills"
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) | Out-Null
        New-Item -ItemType Junction -Path $path -Target $package.destination | Out-Null
        foreach ($file in Get-ChildItem -LiteralPath $package.destination -Recurse -File -Force) {
            $files[$file.FullName] = Hash $file.FullName
        }
        @{ path=$path; relative=[IO.Path]::GetRelativePath($original,$package.destination) }
    }
    $inventory = Join-Path $original 'package-inventory.json'
    Write-Json @{roots=@($bound.packages.destination); files=$files} $inventory
    $activation = Join-Path $gov 'state/activation.json'
    $selector = Join-Path $vaw 'installations/installation.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $activation) | Out-Null
    Write-Json ([ordered]@{
        schemaVersion=1; infrastructureRoot=$vaw; workplacePath=$folder; bindingsPath=$bindings; registryMirrors=@($bindings,$mirror)
        platformVersion=$platformVersion; profileRevision='1'; workplaceRevision='1'; packages=@($bound.packages.destination)
        packageInventoryPath=$inventory; packageInventorySha256=(Hash $inventory); artifactEdition='initial'; sourceCommit=$previous
        privateSettings=@{preserve='fixture'}
    }) $activation
    $registered = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $vaw 'Activate.ps1') -Type Workspace `
        -Root $folder -ActivationId sample) -join "`n" | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $registered.activation.id -ceq 'sample') 'Registration failed.'
    Write-Json @{schemaVersion=1;activationPath=$activation} $selector
    $index = Join-Path $vaw 'registry/activations.json'
    $pins = @{}
    foreach ($member in $members) {
        $root = Join-Path $folder "Repo-$member"
        $child = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $vaw 'Activate.ps1') -Type Project `
            -Root $root -ActivationId $member -ProfileId $member -RegisterOnly) -join "`n" | ConvertFrom-Json
        $locator = Join-Path $root '.governance/state/activation.json'
        Assert ($LASTEXITCODE -eq 0 -and $child.activation.id -ceq $member -and (Read-Json $locator).kind -ceq 'locator') "Member registration failed for $member."
        $pins[$locator] = Hash $locator
        $identityPath = Join-Path $root '.governance/profile.json'
        $pins[$identityPath] = Hash $identityPath
    }
    foreach ($file in $index,$bindings,$companion,$mirror,$second,$inventory,$selector,$rootSkill,$extraDefinition) { $pins[$file] = Hash $file }
    $originalHash = Hash $activation
    $originalTree = Get-HeldFixtureSnapshot $original
    Assert-Selection $original $originalHash

    Add-TestBarriers (Join-Path $vaw 'src/VoidAgent.Activation/AdapterTransition.ps1')
    FixtureGit $vaw @('commit','--quiet','-a','-m','Next fixture platform') | Out-Null
    $head = FixtureGit $vaw @('rev-parse','HEAD')
    Assert (!@(FixtureGit $vaw @('status','--porcelain')).Count) 'Synthetic VAW checkout is dirty.'

    $layout = Join-Path $vaw 'installations'
    $before = Get-HeldFixtureSnapshot $layout
    $check = Invoke-Adapters @('-Check') 10
    Assert ($check.status -ceq 'update_available' -and $check.checkId -cmatch '^[0-9a-f]{16}$') 'Missing checked adapter plan.'
    $expectedKeys = @($members | ForEach-Object { "$_/codex"; "$_/claude" })
    Assert ($check.retirements.Count -eq 8 -and !(Compare-Object $expectedKeys $check.retirements.key -CaseSensitive)) 'Review omitted a legacy adapter retirement.'
    Assert ($check.replacements.Count -eq $(if ($WithCleanup) { 8 } else { 0 })) 'Review has unexpected artifact replacements.'
    if ($WithCleanup) {
        Assert (!(Compare-Object $expectedKeys $check.replacements.key -CaseSensitive)) 'Review omitted a cleanup replacement.'
        foreach ($item in $check.replacements) {
            Assert ($item.from.capability -ceq 'workspace-cleanup/2' -and $item.from.skill -ceq 'void-workspace-cleanup' -and
                ($item.from.contracts -join ',') -ceq 'void.workspace-cleanup/1,void.workspace-cleanup/2' -and
                $item.to.capability -ceq 'build-artifacts/1' -and $item.to.skill -ceq 'void-build-artifacts' -and
                ($item.to.contracts -join ',') -ceq 'void.build-artifacts/1') 'Incorrect build artifact change in review.'
        }
    }
    Assert (@($check.warnings -match 'passive registry').Count -eq 1) 'The passive mirror mismatch was hidden.'
    & (Join-Path $source 'apps/Vaw.Setup.Tests/workspace-adapter-check.ps1') -RuntimeRoot $vaw -WorkspacePath $folder -Id sample
    Assert ((Get-HeldFixtureSnapshot $layout) -ceq $before) 'Check altered the active selection or wrote a candidate.'
    Assert-Selection $original $originalHash
    $bytes = [IO.File]::ReadAllBytes($second)
    try {
        [IO.File]::AppendAllText($second,"`n")
        $stale = Invoke-Adapters @('-CheckId',$check.checkId) 7
        Assert ($stale.status -ceq 'check_stale') 'Preparation accepted changed mirror bytes.'
    } finally { [IO.File]::WriteAllBytes($second,$bytes) }
    Invoke-Adapters @('-Unchecked') -1 | Out-Null
    Invoke-Adapters @('-Apply') -1 | Out-Null
    Invoke-Adapters @('-CheckId',$check.checkId,'-DestinationRoot',$folder) -1 | Out-Null
    $indexBytes = [IO.File]::ReadAllBytes($index)
    try {
        $document = Get-Content -LiteralPath $index -Raw | ConvertFrom-Json -AsHashtable
        $document.activations.beta.ownerPolicy = @('protectPackages')
        Write-Json $document $index
        $held = Invoke-Adapters @('-Check') 11
        Assert ($held.status -ceq 'blocked') 'Member package protection was ignored.'
        if ($WithCleanup) {
            foreach ($rule in 'deny/build-artifacts','deny/workspace-cleanup') {
                $document.activations.beta.ownerPolicy = @($rule)
                Write-Json $document $index
                $held = Invoke-Adapters @('-Check') 11
                Assert ($held.status -ceq 'blocked') "Ignored $rule for a replacement."
            }
        }
    } finally { [IO.File]::WriteAllBytes($index,$indexBytes) }

    $prepared = Invoke-Adapters @('-CheckId',$check.checkId)
    Assert ($prepared.status -ceq 'prepared' -and $prepared.packages -eq 8 -and $prepared.planId -cmatch '^[0-9a-f]{64}$') 'Preparation did not qualify all eight packages.'
    Assert ($prepared.retirements.Count -eq 8 -and !(Compare-Object $check.retirements.key $prepared.retirements.key -CaseSensitive)) 'Preparation changed the reviewed retirements.'
    $changes=ConvertTo-Json -InputObject $check.replacements -Depth 8 -Compress
    Assert ($changes -ceq (ConvertTo-Json -InputObject $prepared.replacements -Depth 8 -Compress) -and
        $changes -ceq (ConvertTo-Json -InputObject (Read-Json $prepared.planPath).replacements -Depth 8 -Compress)) 'The reviewed replacements changed during preparation.'
    Assert ($prepared.discovery.Count -eq 8 -and $prepared.links.Count -eq 8 -and
        !(Compare-Object $expectedKeys $prepared.discovery.key -CaseSensitive) -and
        !(Compare-Object $expectedKeys $prepared.links.key -CaseSensitive) -and
        !@($prepared.discovery | Where-Object { $_.skills -lt 1 }).Count) 'The discovery proof is incomplete.'
    Assert ((Hash $prepared.planPath) -ceq $prepared.planId) 'The plan ID does not match the exact review.'
    Write-Output 'PASS Read-only checks, member policy, stale check refusal and all eight discovery probes.'
    $candidate = $prepared.generation
    foreach ($row in $prepared.links) {
        Assert-Retirement $row.before $true
        Assert-Retirement $row.after $false
        $old = Read-Json (Join-Path $row.before 'void-package.json')
        $new = Read-Json (Join-Path $row.after 'void-package.json')
        $old.capabilities = @($old.capabilities | Where-Object id -CNE 'workspace-deployment')
        $old.skills = @($old.skills -cne 'void-workspace-deployment')
        $old.contracts = @($old.contracts -cne 'void.workspace-deployment/1')
        if ($WithCleanup) {
            $cleanup=$old.capabilities | Where-Object id -CEQ 'workspace-cleanup'
            $cleanup.id='build-artifacts'
            $cleanup.version='1'
            $old.skills=@((@($old.skills -cne 'void-workspace-cleanup') + 'void-build-artifacts') | Sort-Object)
            $old.contracts=@((@($old.contracts -cnotmatch '^void\.workspace-cleanup/') + 'void.build-artifacts/1') | Sort-Object)
        }
        Assert (($old | ConvertTo-Json -Depth 12 -Compress) -ceq ($new | ConvertTo-Json -Depth 12 -Compress)) "Unrelated manifest change for $($row.key)."
    }
    Assert (!(Get-ChildItem -LiteralPath $candidate -Filter private-notes.txt -Recurse -Force)) 'A private file escaped the admitted definition set.'
    $planId = $prepared.planId
    $otherPlan = '0' * 64
    Assert ($candidate -ne $original -and [IO.Path]::GetDirectoryName($candidate) -eq (Join-Path $layout 'deployments')) 'Candidate not isolated in its own generation.'
    Assert-Selection $original $originalHash
    $apply = @('-Apply','-PlanId',$planId)
    $rollback = @('-Rollback','-PlanId',$planId)
    Invoke-Adapters @('-Apply','-PlanId',$otherPlan) -1 | Out-Null
    Invoke-Adapters $rollback -1 | Out-Null
    foreach ($lock in (Join-Path $layout 'update.lock'), (Join-Path $vaw 'registry/activations.lock'), (Join-Path $gov 'state/activation.lock')) {
        $writer = [IO.File]::Open($lock,'OpenOrCreate','ReadWrite','None')
        try { Invoke-Adapters $apply -1 | Out-Null }
        finally { $writer.Dispose() }
        Assert-Selection $original $originalHash
    }
    # Mutate each input independently. Refusal must preserve the changed file as well as the selection.
    $manifest = Join-Path $candidate 'packages/delta/claude/void-package.json'
    foreach ($file in $prepared.planPath, $manifest, (Join-Path $original 'packages/alpha/codex/void-package.json'),
        (Join-Path $profiles 'beta/profile.json'), $mirror, $activation, (Join-Path $vaw 'version.json')) {
        $bytes = [IO.File]::ReadAllBytes($file)
        try {
            [IO.File]::AppendAllText($file,"`n")
            $editedHash = Hash $file
            Invoke-Adapters $apply -1 | Out-Null
            Assert ((Hash $file) -ceq $editedHash) 'A changed input was overwritten.'
        } finally { [IO.File]::WriteAllBytes($file,$bytes) }
        Assert-Selection $original $originalHash
    }
    $extra = Join-Path $candidate 'packages/delta/claude/extra.txt'
    [IO.File]::WriteAllText($extra,'unlisted')
    try { Invoke-Adapters $apply -1 | Out-Null }
    finally { [IO.File]::Delete($extra) }
    $moved = $links[-1].path
    $prior = Get-Target $moved
    $wrong = Get-Target $links[0].path
    [IO.Directory]::Delete($moved,$false)
    New-Item -ItemType Junction -Path $moved -Target $wrong | Out-Null
    Invoke-Adapters $apply -1 | Out-Null
    Assert ((Get-Target $moved) -eq $wrong) 'An unrelated junction was replaced.'
    [IO.Directory]::Delete($moved,$false)
    New-Item -ItemType Junction -Path $moved -Target $prior | Out-Null
    Assert-Selection $original $originalHash
    Write-Output 'PASS Contended writers, changed inputs, tampered package inventory and foreign junction refusals.'

    function Get-ExposureState {
        foreach ($link in $links) {
            if (Test-Path -LiteralPath $link.path) { Get-Target $link.path }
            else { '<missing>' }
        }
    }

    function Assert-AdapterPause([bool]$Pending) {
        foreach ($scope in @($folder) + @($members | ForEach-Object { Join-Path $folder "Repo-$_" })) {
            $state = Get-VoidAgentActivationRestrictions -RuntimeRoot $vaw -Path $scope
            Assert ($state.paused -eq $Pending -and $state.skillsEnabled -ne $Pending) "Incorrect adapter pause at $scope."
        }
    }

    function Assert-Recoverable([string]$Operation, [string]$From, [string]$To, [string]$Before) {
        foreach ($point in 'native link','activation') {
            Stop-AtBarrier $Operation $point
            Assert-AdapterPause $true
            $targets = @(Get-ExposureState)
            if ($point -eq 'native link') {
                $switched = @($links | Where-Object { (Join-Path $To $_.relative) -in $targets })
                Assert ($switched.Count -eq 3 -and @($targets -eq '<missing>').Count -eq 5) "Expected an interrupted $Operation after three of eight links."
            } else {
                Assert ((Hash $activation) -cne $Before -and @($targets -eq '<missing>').Count -eq 8) "Expected no exposure during the activation switch for $Operation."
            }
            $partial = Hash $activation
            Invoke-Adapters @('-Recover','-PlanId',$otherPlan) -1 | Out-Null
            Invoke-Adapters @($Operation,'-PlanId',$planId) -1 | Out-Null
            Assert ((Hash $activation) -ceq $partial -and
                ((Get-ExposureState) -join '|') -ceq ($targets -join '|')) 'Unexpected write during interrupted transition.'
            if ($point -eq 'activation') {
                # An unrelated registration and damage on the abandoned side
                # must not strand this workspace without any discoverable links.
                $unselected = Join-Path $To 'packages/beta/codex/void-package.json'
                $priorBytes = [IO.File]::ReadAllBytes($unselected)
                $changed = Get-Content -LiteralPath $index -Raw | ConvertFrom-Json -AsHashtable
                $changed.activations.other = @{type='project';activationPath=(Join-Path $fixture 'other/.governance/state/activation.json')}
                Write-Json $changed $index
                $newIndexHash = Hash $index
                [IO.File]::AppendAllText($unselected, ' ')
                try {
                    $result = Invoke-Adapters @('-Recover','-PlanId',$planId)
                    Assert ((Hash $index) -ceq $newIndexHash) 'Recovery rewrote another registration.'
                } finally {
                    [IO.File]::WriteAllBytes($index,$indexBytes)
                    [IO.File]::WriteAllBytes($unselected,$priorBytes)
                }
            } else {
                $result = Invoke-Adapters @('-Recover','-PlanId',$planId)
            }
            Assert ($result.status -ceq 'recovered') "Could not recover $Operation after $point."
            Assert-AdapterPause $false
            Assert-Selection $From $Before
            Write-Output "PASS $Operation recovery after the $point switch."
        }
    }

    Import-Module (Join-Path $vaw 'src/VoidAgent.Activation/VoidAgent.Activation.psm1') -Force
    Assert-Recoverable '-Apply' $original $candidate $originalHash
    $result = Invoke-Adapters $apply
    $newHash = Hash $activation
    $active = Read-Json $activation
    Assert ($result.status -ceq 'applied' -and $active.sourceCommit -ceq $head -and $active.privateSettings.preserve -ceq 'fixture') 'Apply changed unrelated settings or selected another source.'
    Assert-Selection $candidate $newHash
    foreach ($link in $links) { Assert-Retirement $link.path $false }
    $current = Invoke-Adapters @('-Check')
    Assert ($current.status -ceq 'up_to_date' -and $current.retirements.Count -eq 0 -and $current.replacements.Count -eq 0) 'Applied selection remains out of date.'
    Assert-Recoverable '-Rollback' $candidate $original $newHash
    $result = Invoke-Adapters $rollback
    Assert ($result.status -ceq 'rolled_back') 'Rollback did not complete.'
    Assert-Selection $original $originalHash
    foreach ($link in $links) { Assert-Retirement $link.path $true }
    Assert ((Get-HeldFixtureSnapshot $original) -ceq $originalTree) 'The original generation changed.'
    Write-Output "PASS: $script:assertions workspace adapter assertions, eight packages and junctions, four interrupted transitions."
} finally {
    foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key,$saved[$key]) }
    $item = Get-Item -LiteralPath $fixture -Force
    if ($item.Parent.FullName -ne $temp -or $item.Name -cnotmatch '^VAW-adapters-[a-f0-9]{32}$' -or
        $item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Refuse to remove an unexpected fixture.' }
    Remove-Item -LiteralPath $item.FullName -Recurse -Force
}
