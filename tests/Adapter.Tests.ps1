$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$adapterModulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Adapters\VoidAgent.Adapters.psm1'
$profilePath = Join-Path $PSScriptRoot 'fixtures\synthetic-profile\profiles\sample\profile.json'
Import-Module $adapterModulePath -Force

$platformVersion = (Get-Content -LiteralPath (Join-Path $PSScriptRoot '../version.json') -Raw | ConvertFrom-Json).version
$publicVersion = ($platformVersion.Split('.')[0..2] -join '.')
$components = $platformVersion.Split('.')
$nextRevision = $publicVersion + '.' + ([int]$components[3] + 1)
$script:assertions = 0

function Assert-Equal {
    param($Expected, $Actual, [Parameter(Mandatory = $true)][string]$Message)
    $script:assertions++
    if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." }
}

function Assert-True {
    param([bool]$Value, [Parameter(Mandatory = $true)][string]$Message)
    $script:assertions++
    if (-not $Value) { throw $Message }
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = Join-Path $tempRoot ('VoidAgentWorkplace-adapter-tests-' + [Guid]::NewGuid().ToString('N'))
$resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
if (-not $resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($resolvedTestRoot)).StartsWith('VoidAgentWorkplace-adapter-tests-', [StringComparison]::Ordinal)) {
    throw "Refusing to use unsafe test directory '$resolvedTestRoot'."
}
New-Item -ItemType Directory -Path $resolvedTestRoot | Out-Null

try {
    $verification = Test-VoidAgentAdapterRegistry -ProfilePath $profilePath
    Assert-True $verification.Valid "Adapter registry failed: $($verification.Errors -join ' | ')"
    Assert-Equal 'sample' $verification.ProfileId 'Profile ID mismatch.'
    Assert-Equal '1' $verification.ProfileRevision 'Profile revision mismatch.'
    Assert-Equal 2 $verification.AgentCount 'Agent count mismatch.'
    $registered = (Get-Content -LiteralPath (Join-Path $PSScriptRoot '../capabilities/registry.json') -Raw | ConvertFrom-Json).capabilities
    Assert-Equal $registered.Count $verification.CapabilityCount 'Capability count mismatch.'
    Assert-Equal 26 $verification.GlobalSkillCount 'Global manifest skill count mismatch.'
    Assert-Equal 1 $verification.ProfileSkillCount 'Profile skill count mismatch.'
    Assert-Equal $platformVersion $verification.PlatformVersion 'Platform version mismatch.'

    $whatIfRoot = Join-Path $resolvedTestRoot 'what-if'
    $whatIfInstall = Install-VoidAgentProfileAdapter `
        -ProfilePath $profilePath -Adapter codex -DestinationRoot $whatIfRoot -WhatIf
    Assert-Equal 'would_install' $whatIfInstall.status 'WhatIf installation status mismatch.'
    Assert-True (-not (Test-Path -LiteralPath $whatIfRoot)) 'WhatIf installation changed the destination.'

    $codexRoot = Join-Path $resolvedTestRoot 'codex'
    $codexInstall = Install-VoidAgentProfileAdapter `
        -ProfilePath $profilePath -Adapter codex -DestinationRoot $codexRoot
    Assert-Equal 'installed' $codexInstall.status 'Codex installation failed.'
    Assert-Equal 9 $codexInstall.installedSkillCount 'Codex installed skill count mismatch.'
    Assert-Equal 9 @(Get-ChildItem -Directory -LiteralPath $codexRoot).Count 'Codex destination count mismatch.'
    Assert-True (Test-Path -LiteralPath (Join-Path $codexRoot 'void-package.json') -PathType Leaf) 'Package manifest is missing.'
    Assert-True (Test-Path -LiteralPath (Join-Path $codexRoot 'project-binding\scripts\runtime\schemas\platform\project-profile.schema.json') -PathType Leaf) 'Installed schema runtime is missing.'
    Assert-True (Test-Path -LiteralPath (Join-Path $codexRoot 'sample-review\SKILL.md') -PathType Leaf) 'Installed sample skill is missing.'
    $packageManifest = Get-Content -Raw -LiteralPath (Join-Path $codexRoot 'void-package.json') | ConvertFrom-Json
    Assert-Equal $platformVersion $packageManifest.platformVersion 'Package platform version mismatch.'
    $installedVerifier = Join-Path $codexRoot 'project-binding\scripts\verify-platform.ps1'
    $verifyOutput = @(& $installedVerifier)
    $installedVerification = ($verifyOutput -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-True $installedVerification.Valid 'Installed runtime did not validate itself.'
    $installedVersionScript = Join-Path $codexRoot 'project-binding\scripts\get-version.ps1'
    $versionOutput = @(& $installedVersionScript)
    $installedVersion = ($versionOutput -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-Equal $platformVersion $installedVersion.version 'Installed runtime version mismatch.'
    Assert-Equal $publicVersion $installedVersion.publicVersion 'Installed public version mismatch.'
    $installedWorkflowScript = Join-Path $codexRoot 'project-binding\scripts\new-workflow-state.ps1'
    $workflowOutput = @(& $installedWorkflowScript `
        -RecordId installed-workflow `
        -AgentId codex `
        -AdapterId void-workflow `
        -ProfileId sample `
        -ProfileRevision 1)
    $installedWorkflow = ($workflowOutput -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-Equal 'ready' $installedWorkflow.payload.state 'Installed workflow runtime failed.'

    Assert-True (Test-Path -LiteralPath (Join-Path $codexRoot 'void-validation-workspace\SKILL.md') -PathType Leaf) 'Installed validation workspace skill is missing.'
    $installedStore = Join-Path $resolvedTestRoot 'installed-shared-store'
    $installedLookup = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $codexRoot 'project-binding\scripts\shared-store.ps1') `
        lookup -Key 'tool:absent-1' -StoreRoot $installedStore)
    Assert-Equal 0 $LASTEXITCODE 'Installed shared store command failed.'
    Assert-True (-not (($installedLookup -join [Environment]::NewLine) | ConvertFrom-Json).found) 'Installed shared store lookup mismatch.'

    $installedCampaignScript = Join-Path $codexRoot 'project-binding\scripts\invoke-campaign.ps1'
    foreach ($executeCampaign in @($false, $true)) {
        $campaignArgs = @('-NoProfile', '-NonInteractive', '-File', $installedCampaignScript,
            '-CampaignPath', 'missing-campaign.json', '-RepositoryPath', 'missing-repository')
        if ($executeCampaign) { $campaignArgs += '-Execute' }
        $frozenOutput = @(& pwsh @campaignArgs 2>&1)
        Assert-True ($LASTEXITCODE -ne 0) 'Installed campaign entrypoint must fail while frozen.'
        Assert-True (($frozenOutput -join "`n") -like '*Campaigns are frozen*') 'Installed campaign must stop before reading inputs.'
    }

    $claudeRoot = Join-Path $resolvedTestRoot 'claude'
    $claudeInstall = Install-VoidAgentProfileAdapter `
        -ProfilePath $profilePath -Adapter claude -DestinationRoot $claudeRoot
    Assert-Equal 'installed' $claudeInstall.status 'Claude installation failed.'
    Assert-Equal 9 $claudeInstall.installedSkillCount 'Claude installed skill count mismatch.'
    Assert-Equal 9 @(Get-ChildItem -Directory -LiteralPath $claudeRoot).Count 'Claude destination count mismatch.'

    foreach ($installedRoot in @($codexRoot, $claudeRoot)) {
        Assert-True (!(Test-Path -LiteralPath (Join-Path $installedRoot 'void-changelog')) -and
            !(Test-Path -LiteralPath (Join-Path $installedRoot 'project-binding/scripts/changelog.ps1'))) 'Changelog must be opt-in.'
        $controller = Join-Path $installedRoot 'project-binding/scripts/start-controller.ps1'
        Assert-True (Test-Path -LiteralPath $controller -PathType Leaf) 'Installed controller entrypoint is missing.'
        $controllerRuntime = Join-Path $installedRoot 'project-binding/scripts/runtime'
        $controllerOutput = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'Controller.Tests.ps1') -InfrastructureRoot $controllerRuntime 2>&1)
        Assert-Equal 0 $LASTEXITCODE "Installed controller author tests failed: $($controllerOutput -join ' ')"
        $transportOutput = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'ControllerTransport.Tests.ps1') -ControllerScript $controller 2>&1)
        Assert-Equal 0 $LASTEXITCODE "Installed controller transport author tests failed: $($transportOutput -join ' ')"
        $installedScripts = Join-Path $installedRoot 'project-binding\scripts'
        $trackingTests = @(& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'DocumentationTracking.Tests.ps1') `
            -InfrastructureRoot (Join-Path $installedScripts 'runtime') `
            -CheckerScript (Join-Path $installedScripts 'checkdocs.ps1') 2>&1)
        Assert-Equal 0 $LASTEXITCODE "Installed tracking suite failed: $($trackingTests -join ' ')"
        $trackingTests | Write-Output
        $recordTests = @(& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Records.Tests.ps1') `
            -InfrastructureRoot (Join-Path $installedScripts 'runtime') `
            -ProfilesPath (Join-Path $installedScripts 'runtime\profiles') `
            -ReaderScriptPath (Join-Path $installedScripts 'read-record.ps1') 2>&1)
        Assert-Equal 0 $LASTEXITCODE 'Installed shared-record contract suite failed.'
        $recordTests | Write-Output
        foreach ($suite in @('WorkflowPersistence.Tests.ps1', 'CheckpointScope.Tests.ps1')) {
            $stateTests = @(& pwsh -NoProfile -File (Join-Path $PSScriptRoot $suite) `
                -InfrastructureRoot (Join-Path $installedScripts 'runtime') -ScriptsPath $installedScripts 2>&1)
            Assert-Equal 0 $LASTEXITCODE "Installed $suite failed."
            $stateTests | Write-Output
        }
    }

    $overwriteBlocked = $false
    try {
        Install-VoidAgentProfileAdapter `
            -ProfilePath $profilePath -Adapter codex -DestinationRoot $codexRoot | Out-Null
    }
    catch { $overwriteBlocked = $true }
    Assert-True $overwriteBlocked 'Adapter installation must not overwrite existing skills.'

    $repository = Join-Path $resolvedTestRoot 'repository'
    New-Item -ItemType Directory -Path $repository | Out-Null
    & git -C $repository init --initial-branch=main | Out-Null
    & git -C $repository remote add origin 'https://example.test/acme/sample.git'
    Set-Content -LiteralPath (Join-Path $repository 'PROJECT.md') -Value '# Synthetic project' -Encoding utf8NoBOM
    $bindingsPath = Join-Path $resolvedTestRoot 'bindings.json'
    $installedRegister = Join-Path $codexRoot 'project-binding\scripts\register-project-binding.ps1'
    & $installedRegister `
        -RepositoryPath $repository `
        -RemoteName origin `
        -ProfileId sample `
        -ProfileRevision 1 `
        -BindingsPath $bindingsPath | Out-Null
    Assert-Equal 0 $LASTEXITCODE 'Installed binding registration failed.'
    $installedResolver = Join-Path $codexRoot 'project-binding\scripts\resolve-project-binding.ps1'
    $output = @(& $installedResolver -RepositoryPath $repository -BindingsPath $bindingsPath)
    Assert-Equal 0 $LASTEXITCODE 'Installed binder failed.'
    $resolved = ($output -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-Equal 'bound' $resolved.status 'Installed binder did not resolve the synthetic repository.'
    Assert-Equal 'sample' $resolved.profileId 'Installed binder returned the wrong profile.'
    Assert-Equal '1' $resolved.profileRevision 'Installed binder returned the wrong revision.'

    $storedBindings = Get-Content -Raw -LiteralPath $bindingsPath | ConvertFrom-Json
    $storedBindings.bindings[0].profileRevision = '0'
    [IO.File]::WriteAllText($bindingsPath, ($storedBindings | ConvertTo-Json -Depth 10))
    & $installedRegister -RepositoryPath $repository -RemoteName origin -ProfileId sample `
        -ProfileRevision 1 -BindingsPath $bindingsPath -Force | Out-Null
    Assert-Equal 0 $LASTEXITCODE 'Installed binding replacement failed.'
    $storedBindings = Get-Content -Raw -LiteralPath $bindingsPath | ConvertFrom-Json
    Assert-Equal '1' $storedBindings.bindings[0].profileRevision 'Installed binding revision was not updated.'

    $installedUpdater = Join-Path $codexRoot 'project-binding\scripts\update-version.ps1'
    $installedVersionPath = Join-Path $codexRoot 'project-binding\scripts\runtime\version.json'
    $sourceVersionPath = Join-Path $PSScriptRoot '..\version.json'
    $sourceVersionHash = (Get-FileHash -LiteralPath $sourceVersionPath).Hash
    $runtimeVersionHash = (Get-FileHash -LiteralPath $installedVersionPath).Hash
    $missingTargetOutput = @(& pwsh -NoProfile -NonInteractive -File $installedUpdater `
        -Component revision -ExpectedVersion $platformVersion 2>&1)
    Assert-True ($LASTEXITCODE -ne 0) 'Installed updater must require an explicit product version path.'
    Assert-True (($missingTargetOutput -join ' ') -like '*VersionPath*') 'Missing target was not identified.'
    Assert-Equal $runtimeVersionHash (Get-FileHash -LiteralPath $installedVersionPath).Hash 'Missing target changed the installed version.'

    foreach ($updater in @($installedUpdater, (Join-Path $PSScriptRoot '..\scripts\update-version.ps1'))) {
        $blockedOutput = @(& pwsh -NoProfile -NonInteractive -File $updater `
            -VersionPath $installedVersionPath -Component revision -ExpectedVersion $platformVersion 2>&1)
        Assert-True ($LASTEXITCODE -ne 0) 'A derived package version must not be writable through either updater.'
        Assert-True (($blockedOutput -join ' ') -like '*installed adapter package*') 'Derived package rejection was not identified.'
    }
    Assert-Equal $runtimeVersionHash (Get-FileHash -LiteralPath $installedVersionPath).Hash 'Explicit package target changed installed provenance.'

    $productVersionPath = Join-Path $resolvedTestRoot 'product-version.json'
    Copy-Item -LiteralPath $sourceVersionPath -Destination $productVersionPath
    $updatedProduct = (& $installedUpdater -VersionPath $productVersionPath `
        -Component revision -ExpectedVersion $platformVersion | Out-String) | ConvertFrom-Json
    Assert-Equal $nextRevision $updatedProduct.version 'Installed updater did not update the selected product.'
    Assert-Equal $nextRevision (Get-Content -Raw -LiteralPath $productVersionPath | ConvertFrom-Json).version 'Selected product version was not persisted.'
    Assert-Equal $runtimeVersionHash (Get-FileHash -LiteralPath $installedVersionPath).Hash 'Product update changed package provenance.'
    Assert-Equal $sourceVersionHash (Get-FileHash -LiteralPath $sourceVersionPath).Hash 'Product update changed the VAW source version.'

    $tamperedVersion = Get-Content -Raw -LiteralPath $installedVersionPath | ConvertFrom-Json
    $tamperedVersion.version = '0.1.0.9'
    [IO.File]::WriteAllText($installedVersionPath, ($tamperedVersion | ConvertTo-Json))
    $tamperOutput = @(& pwsh -NoProfile -NonInteractive -File $installedVerifier)
    Assert-True ($LASTEXITCODE -ne 0) 'Installed verification must fail on version provenance drift.'
    $tamperResult = ($tamperOutput -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-True (-not $tamperResult.Valid) 'Changed runtime version was accepted with the old package manifests.'

    $controllerProfiles = Join-Path $resolvedTestRoot 'controller-profiles'
    New-Item -ItemType Directory -Path $controllerProfiles | Out-Null
    Copy-Item -LiteralPath (Split-Path -Parent $profilePath) -Destination (Join-Path $controllerProfiles 'sample') -Recurse
    $controllerProfile = Join-Path $controllerProfiles 'sample/profile.json'
    $compositionPath = Join-Path $controllerProfiles 'sample/composition.json'
    $composition = Get-Content -Raw -LiteralPath $compositionPath | ConvertFrom-Json
    $composition.capabilities += [pscustomobject]@{id = 'execution-control'; version = '1'}
    $composition.capabilities += [pscustomobject]@{id = 'changelog'; version = '1'}
    $composition | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $compositionPath -Encoding utf8NoBOM
    & git -C $repository -c user.name=Fixture -c user.email=fixture@example.test -c commit.gpgSign=false -c core.hooksPath=disabled commit --quiet --allow-empty -m 'Start test history'
    Assert-Equal 0 $LASTEXITCODE 'Could not create synthetic release history.'
    $head = & git -C $repository rev-parse HEAD
    foreach ($agent in @('codex', 'claude')) {
        $destination = Join-Path $resolvedTestRoot ("selected-controller-" + $agent)
        $selectedInstall = Install-VoidAgentProfileAdapter -ProfilePath $controllerProfile -Adapter $agent -DestinationRoot $destination
        Assert-Equal 'installed' $selectedInstall.status 'Skill-free selected capability did not package.'
        $selectedManifest = Get-Content -Raw -LiteralPath (Join-Path $destination 'void-package.json') | ConvertFrom-Json
        Assert-True (@($selectedManifest.capabilities | Where-Object id -CEQ 'execution-control').Count -eq 1) 'Selected capability is missing from package provenance.'
        Assert-True ($selectedManifest.contracts -ccontains 'void.execution-control/1') 'Selected runtime contract is missing from package provenance.'
        Assert-True ('void-changelog' -cin $selectedManifest.skills -and 'void.changelog/1' -cin $selectedManifest.contracts -and
            (Test-Path -LiteralPath (Join-Path $destination 'void-changelog/SKILL.md') -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $destination 'project-binding/scripts/runtime/contracts/changelog/changelog-template.md') -PathType Leaf)) "Missing $agent changelog package resources."
        $command = Join-Path $destination 'project-binding/vaw.ps1'
        $detail = & pwsh -NoProfile -NonInteractive -File $command skills show void-changelog -RepositoryPath $repository -BindingsPath $bindingsPath -Json
        Assert-Equal 0 $LASTEXITCODE "Installed $agent changelog discovery failed."
        $catalog = ($detail -join "`n") | ConvertFrom-Json
        Assert-True ($catalog.complete -and $catalog.skills[0].contracts[0].id -ceq 'void.changelog/1' -and
            $catalog.skills[0].contracts[0].read -and !$catalog.skills[0].contracts[0].write) "Unexpected $agent changelog contract."
        $notes = Join-Path $destination 'project-binding/scripts/changelog.ps1'
        $history = & pwsh -NoProfile -NonInteractive -File $notes history -Repository $repository -From HEAD -To HEAD
        Assert-Equal 0 $LASTEXITCODE "Installed $agent changelog history failed."
        $range = ($history -join "`n") | ConvertFrom-Json
        Assert-True ($range.base -ceq $head -and $range.head -ceq $head -and $range.commits -is [array] -and
            !$range.commits.Count) "Installed $agent history did not return the empty range at HEAD."
        $selectedVerifier = Join-Path $destination 'project-binding/scripts/verify-platform.ps1'
        $selectedVerification = (& $selectedVerifier | Out-String) | ConvertFrom-Json
        Assert-True $selectedVerification.Valid 'Selected controller package failed platform checks.'
    }
    Write-Output "PASS: $script:assertions adapter assertions"
}
finally {
    if (Test-Path -LiteralPath $resolvedTestRoot) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
