[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('status')][string]$Action,
    [string]$RepositoryPath = (Get-Location).Path,
    [string]$WorkspacePath,
    [string]$BindingsPath,
    [string]$ProfilesPath,
    [string]$WorkplacesPath,
    [string]$ActivationPath,
    [string]$InfrastructureRoot,
    [string]$Id
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Read-Check([string]$Path, [hashtable]$Arguments) {
    try {
        $result = & $Path @Arguments | ConvertFrom-Json -AsHashtable
        if ($result -isnot [System.Collections.IDictionary]) { throw "Invalid JSON report from '$Path'." }
        $result
    }
    catch { @{ status = 'error'; message = $_.Exception.Message } }
}

function Read-Map([string]$Path) {
    [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true)) | ConvertFrom-Json -AsHashtable
}

function File-Sha256([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Assert-PlainPath([string]$Path) {
    for ($part = $Path; $part; $part = [IO.Path]::GetDirectoryName($part)) {
        $item = Get-Item -LiteralPath $part -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Inspection cannot traverse a linked package or inventory path: '$part'."
        }
    }
}

function Assert-CurrentPackage([string]$Path) {
    $manifest = Read-Map (Join-Path $Path 'void-package.json')
    if (@($manifest.capabilities | Where-Object id -CEQ 'worktree-closure').Count) {
        throw 'This package declares a permanently retired capability.'
    }
}

function Test-SelectedPackages($Selection) {
    try {
        $roots = @($Selection['packages'] | Where-Object { $_ })
        if (-not $roots.Count) { return @{ state = 'inactive'; status = 'no_packages' } }
        if (-not $Selection['packageInventoryPath'] -or -not $Selection['packageInventorySha256']) {
            return @{ state = 'not_checked'; status = 'inventory_not_pinned'; count = $roots.Count }
        }
        $inventoryPath = [IO.Path]::GetFullPath([string]$Selection.packageInventoryPath)
        Assert-PlainPath $inventoryPath
        if ((File-Sha256 $inventoryPath) -cne $Selection.packageInventorySha256) {
            throw 'The package inventory differs from the selected hash.'
        }
        $inventory = Read-Map $inventoryPath
        if (-not $inventory['roots'] -or -not $inventory['files'] -or (Compare-Object $roots @($inventory.roots))) {
            throw 'The package roots differ from the inventory.'
        }
        $files = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($root in $roots) {
            $path = [IO.Path]::GetFullPath([string]$root)
            Assert-PlainPath $path
            Assert-CurrentPackage $path
            $items = @(Get-ChildItem -LiteralPath $path -Recurse -Force)
            if (@($items | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) {
                throw "Linked entry found in package '$path'."
            }
            foreach ($item in ($items | Where-Object { -not $_.PSIsContainer })) {
                if (-not $files.Add($item.FullName) -or
                    (File-Sha256 $item.FullName) -cne $inventory.files[$item.FullName]) {
                    throw "Missing or changed inventory entry for '$($item.FullName)'."
                }
            }
        }
        if ($files.Count -eq 0 -or $files.Count -ne $inventory.files.Count) { throw 'The package file set differs from the inventory.' }
        @{ state = 'working'; status = 'inventory_verified'; count = $roots.Count; files = $files.Count }
    } catch {
        @{ state = 'broken'; status = 'inventory_invalid'; message = $_.Exception.Message }
    }
}

function Read-SkillCatalog([string]$Scripts, [string]$Repository, [string]$Profile, [string]$Agent) {
    $catalog = Read-Check (Join-Path $Scripts 'skills.ps1') @{ Action = 'list'; RepositoryPath = $Repository; Json = $true }
    $complete = $catalog['complete'] -eq $true -and $catalog['profileId'] -ceq $Profile -and $catalog['agent'] -ceq $Agent
    [ordered]@{
        profile = $Profile; agent = $Agent; complete = $complete
        count = @($catalog['skills'] | Where-Object { $_ }).Count
        status = if ($complete) { 'complete' } elseif ($catalog['status']) { $catalog['status'] } else { 'incomplete' }
        diagnostics = @($catalog['diagnostics'] | Where-Object { $_ })
        message = $catalog['message']
    }
}

try {
    if ($WorkspacePath -and $PSBoundParameters.ContainsKey('RepositoryPath')) {
        throw 'Select either -RepositoryPath or -WorkspacePath.'
    }
    if ($ActivationPath -and ($BindingsPath -or $ProfilesPath -or $WorkplacesPath)) {
        throw 'Activation selection cannot be combined with explicit registry or definition paths.'
    }
    if ($WorkplacesPath -and -not $WorkspacePath) { throw '-WorkplacesPath requires -WorkspacePath.' }

    $runtime = Join-Path $PSScriptRoot 'runtime'
    $installed = Test-Path -LiteralPath $runtime -PathType Container
    if ($installed -and ($ProfilesPath -or $WorkplacesPath)) { throw 'Installed inspection uses pinned definitions.' }
    $root = if ($installed) { $runtime } else { Split-Path -Parent $PSScriptRoot }
    Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1') -Force

    . (Join-Path $root 'src/VoidAgent.Filesystem/Storage.ps1')
    $location = (Get-Location).ProviderPath
    if ($BindingsPath) { $BindingsPath = [IO.Path]::GetFullPath($BindingsPath, $location) }
    if ($ProfilesPath) { $ProfilesPath = [IO.Path]::GetFullPath($ProfilesPath, $location) }
    if ($WorkplacesPath) { $WorkplacesPath = [IO.Path]::GetFullPath($WorkplacesPath, $location) }
    if ($ActivationPath) { $ActivationPath = [IO.Path]::GetFullPath($ActivationPath, $location) }
    $scope = if ($WorkspacePath) { 'workspace' } else { 'project' }
    $target = [IO.Path]::GetFullPath($(if ($WorkspacePath) { $WorkspacePath } else { $RepositoryPath }), $location)
    $repo = $null
    if ($scope -eq 'project') {
        try { $repo = (Get-VoidAgentRepositoryContext -RepositoryPath $target).Root } catch {}
    }
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $resolved = $null
    if ($Id -and ($BindingsPath -or $ProfilesPath -or $WorkplacesPath)) { throw 'An ID requires the registered definitions.' }
    if ($InfrastructureRoot -and !$BindingsPath -and !$ProfilesPath -and !$WorkplacesPath) {
        Import-Module (Join-Path $root 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
        $query = @{ InfrastructureRoot=$InfrastructureRoot; Optional=!$Id }
        if ($Id) { $query.Id=$Id }
        if (!$Id -or $WorkspacePath -or $PSBoundParameters.ContainsKey('RepositoryPath')) {
            $query.Path = if ($repo) { $repo } else { $target }
        }
        $resolved = Resolve-VoidAgentScope @query
        if ($resolved) {
            if ($ActivationPath -and !$ActivationPath.Equals($resolved.selectionPath,$comparison)) {
                throw 'Explicit activation and verified package owner disagree.'
            }
            if (($WorkspacePath -and $resolved.type -ne 'workspace') -or
                ($PSBoundParameters.ContainsKey('RepositoryPath') -and $resolved.type -ne 'project')) {
                throw 'Path type and registered target disagree.'
            }
            $scope = $resolved.type
            $target = $resolved.root
            $repo = if ($scope -eq 'project') { $target }
            $ActivationPath = $resolved.selectionPath
        }
    }
    $generation = if ($InfrastructureRoot) { Get-VawGenerationContext $InfrastructureRoot }
    if ($generation -and $generation.inspectionOnly) {
        if (!$resolved -or !$resolved.inspectionOnly) { throw 'Inspection requires a verified registration or member.' }
        $proof = if ($resolved['setup'] -ceq 'completed') {
            Test-VawStandaloneGeneration $resolved.root $generation.selectedVersion
        } else {
            Test-VawGenerationInventory $InfrastructureRoot (Read-Map $resolved.selectionPath) -Full
        }
        $detail = if ($proof.full) { 'inventory_verified' } else { 'adapter_receipt_verified' }
        [ordered]@{contractId='void.installation-check/1'; status='attention'; scope=$scope; target=$target
            context=@{mode='inspection_only'; identity=@{id=$resolved.id; packageOwner=$resolved.packageOwner}}
            checks=@{installation=@{state='attention';status='inspection_only'}
                packages=@{state='working';status=$detail;detail=$proof}
                skills=@{state='not_checked';status='older_adapters_not_executed'}}
            capabilities=@()} | ConvertTo-Json -Depth 12
        exit 10
    }
    $context = [ordered]@{ mode = $(if ($installed) { 'installed_package' } else { 'source' }); registry = $null; activation = $null }
    $checks = [ordered]@{
        installation = @{ state = 'inactive'; status = 'no_selection_for_target' }
        binding = @{ state = 'not_checked'; status = 'not_run' }
        packages = @{ state = 'inactive'; status = 'no_package_selection' }
        skills = @{ state = 'not_checked'; status = 'no_inspected_packages' }
        baseline = @{ state = 'not_checked'; status = 'no_selection_for_target' }
    }
    $selection = $null
    $binding = $null
    $members = @()
    $capabilities = @()
    $canResolve = $true
    $scripts = $PSScriptRoot
    $standalone = $null
    $workspaceLocator = $false
    if ($resolved -and $scope -eq 'workspace' -and !$resolved.installedSelection) {
        # Registration alone does not select a generation. Do not send the
        # workspace locator to installation.ps1 as a package inventory.
        $locator = Read-Map $resolved.activationPath
        $workspaceLocator = $locator['kind'] -ceq 'locator' -and $locator['type'] -ceq 'workspace' -and
            $locator['id'] -ceq $resolved.id -and !$locator.Contains('packages') -and !$locator.Contains('platformVersion')
    }
    $packageAgents = @{}
    if ($repo -and !$BindingsPath -and !$ProfilesPath) {
        $projectLocator = Join-Path (Get-VawProjectState $repo) 'activation.json'
        $setupPath = Join-Path (Get-VawProjectState $repo) 'project-setup.json'
        $candidate = if ($ActivationPath) { $ActivationPath }
            elseif (Test-Path -LiteralPath $setupPath -PathType Leaf) { $projectLocator }
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            $locator = Read-Map $candidate
            if ($locator['type'] -ceq 'project' -and $locator['kind'] -ceq 'locator') {
                if (!$candidate.Equals($projectLocator, $comparison)) { throw 'Select the canonical project activation locator.' }
                Import-Module (Join-Path $root 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
                $standalone = Get-VoidAgentProjectActivation -RepositoryRoot $repo
                if (!$standalone) { throw 'The standalone project activation could not be resolved.' }
            }
        }
    }
    if ($standalone) {
        $context.mode = 'standalone_project'
        $context.activation = $standalone.activationPath
        $canResolve = $false
        if ($standalone.paused) {
            $checks.installation = @{state='paused';status='paused'}
        } elseif (!(Test-Path -LiteralPath $setupPath -PathType Leaf)) {
            $checks.installation = @{state='inactive';status='project_not_set_up'}
        } else {
            try {
                Assert-PlainPath $setupPath
                $setup = Read-Map $setupPath
                if ($setup['status'] -cne 'completed' -or !$setup['bindingsPath'] -or !$setup['adapters'] -or
                    !$setup['profileId'] -or !$setup['profileRevision']) { throw 'The project adapter setup is incomplete.' }
                foreach ($agent in $setup.adapters.Keys) {
                    $adapter = $setup.adapters[$agent]
                    if ($agent -cnotin 'codex','claude' -or $adapter['status'] -cne 'validated' -or
                        ![IO.Path]::IsPathFullyQualified([string]$adapter['destinationRoot'])) { throw "Invalid setup record for '$agent'." }
                    $package = [IO.Path]::GetFullPath($adapter.destinationRoot)
                    Assert-PlainPath $package
                    Assert-CurrentPackage $package
                    if ($packageAgents.ContainsKey($package)) { throw 'The project setup repeats a package destination.' }
                    $packageAgents[$package] = $agent
                }
                $selection = @{packages=@($packageAgents.Keys | Sort-Object);platformVersion=(Read-Map (Join-Path $standalone.infrastructureRoot 'version.json')).version}
                $setupCapabilityIds = @($setup.capabilities | Where-Object selected | ForEach-Object { "$($_.id)/$($_.version)" })
                $checks.installation = @{state='working';status='project_setup_completed'}
                $checks.packages = @{state='present';status='project_setup_receipt';count=$packageAgents.Count}
                $BindingsPath = $setup.bindingsPath
                $scripts = Join-Path $selection.packages[0] 'project-binding/scripts'
                $canResolve = $true
            } catch {
                $checks.installation = @{state='broken';status='project_setup_invalid';message=$_.Exception.Message}
            }
        }
    } elseif ($workspaceLocator) {
        $context.activation = $resolved.activationPath
        $checks.installation = @{ state = 'inactive'; status = 'workspace_registered' }
        $canResolve = $false
    } elseif ($BindingsPath -or $ProfilesPath -or $WorkplacesPath) {
        $checks.installation = @{ state = 'not_checked'; status = 'explicit_context' }
    } else {
        $options = @{ Action = 'status'; IncludeSelection = $true }
        if ($ActivationPath) { $options.ActivationPath = $ActivationPath }
        $installation = Read-Check (Join-Path $PSScriptRoot 'installation.ps1') $options
        if ($installation['activationPath']) {
            $record = Read-Map $installation.activationPath
            $workplace = [string]$record['workplacePath']
            $projectRoot = [string]$record['repositoryPath']
            $matches = if ($scope -eq 'workspace') {
                $workplace -and $target.TrimEnd('\','/').Equals($workplace.TrimEnd('\','/'), $comparison)
            } else {
                $repo -and (($projectRoot -and $repo.Equals($projectRoot.TrimEnd('\','/'), $comparison)) -or
                    ($workplace -and [string]::Equals((Split-Path -Parent $repo), $workplace.TrimEnd('\','/'), $comparison) -and
                        -not (Split-Path -Leaf $repo).Equals('.governance', $comparison)))
            }
            if ($matches) {
                $selection = $record
                $context.mode = 'selected'
                $context.activation = $installation.activationPath
                $state = switch ($installation.status) {
                    'ok' { 'working' }
                    'warning' { 'attention' }
                    'paused' { 'paused' }
                    'retained' { 'inactive' }
                    default { 'broken' }
                }
                $checks.installation = @{ state = $state; status = $installation.status; detail = $installation }
                $checks.packages = Test-SelectedPackages $selection
                $canResolve = $state -in @('working', 'attention') -and $checks.packages.state -eq 'working'
                if ($canResolve) { $scripts = Join-Path $selection.packages[0] 'project-binding/scripts' }
                $BindingsPath = [string]$selection['bindingsPath']
                if (-not $BindingsPath) {
                    $checks.installation.state = 'broken'
                    $checks.installation.status = 'selected_registry_missing'
                    $canResolve = $false
                }
            } elseif ($ActivationPath) {
                throw 'The requested target does not belong to the specified activation.'
            }
        } elseif ($installation.status -ne 'unconfigured') {
            $checks.installation = @{ state = 'broken'; status = $installation.status; message = $installation['message'] }
            $canResolve = $false
        }
    }
    if (-not $BindingsPath -and -not $selection) {
        $BindingsPath = if ($installed) {
            Get-VoidAgentDefaultBindingsPath -RuntimePath (Join-Path $PSScriptRoot '../runtime.json')
        } else { Get-VoidAgentDefaultBindingsPath }
    }
    if ($BindingsPath) { $context.registry = [IO.Path]::GetFullPath($BindingsPath) }

    $manifestRows = @()
    if ($canResolve) {
        $arguments = @{ BindingsPath = $BindingsPath }
        if ($ProfilesPath) { $arguments.ProfilesPath = $ProfilesPath }
        if ($scope -eq 'workspace') {
            $arguments.WorkplacePath = $target
            if ($WorkplacesPath) { $arguments.WorkplacesPath = $WorkplacesPath }
            if ($selection) { $arguments.PackageRoot = @($selection.packages) }
            $binding = Read-Check (Join-Path $scripts 'resolve-workplace-binding.ps1') $arguments
            $members = @($binding['members'] | Where-Object { $_ })
        } else {
            $arguments.RepositoryPath = $target
            $binding = Read-Check (Join-Path $scripts 'resolve-project-binding.ps1') $arguments
            if ($binding.status -ceq 'bound') {
                $members = @(@{ profileId = $binding.profileId; repositoryRoot = $binding.repositoryRoot })
            }
        }
        $bindingState = switch ($binding.status) {
            'bound' { 'working' }
            'workplace_bound' { 'working' }
            'binding_required' { 'inactive' }
            'workplace_binding_required' { 'inactive' }
            'remote_required' { 'inactive' }
            default { 'broken' }
        }
        $checks.binding = @{ state = $bindingState; status = $binding.status; detail = $binding }

        if ($bindingState -eq 'working' -and ($selection -or $installed)) {
            try {
                $packageRoots = if ($selection) { @($selection.packages) } else { @([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))) }
                $manifestRows = @(foreach ($package in $packageRoots) {
                    $manifestPath = Join-Path $package 'void-package.json'
                    if ($standalone) { Assert-PlainPath $manifestPath }
                    $manifest = Read-Map $manifestPath
                    $member = $members | Where-Object profileId -CEQ $manifest.profileId
                    if ($standalone) {
                        $manifestCapabilities = @($manifest.capabilities | ForEach-Object { "$($_.id)/$($_.version)" })
                        $recorded = $setup.adapters[$packageAgents[$package]]
                        $expectedIds = $setupCapabilityIds
                        if ($recorded.Contains('capabilityIds')) {
                            $expectedIds = @($setup.capabilities | Where-Object { $_.selected -and $_.id -cin $recorded.capabilityIds } |
                                ForEach-Object { "$($_.id)/$($_.version)" })
                            if ($expectedIds.Count -ne $recorded.capabilityIds.Count) { throw 'Invalid adapter capability selection.' }
                        }
                        if (!$member -or $manifest.agentId -cne $packageAgents[$package] -or $manifest.profileId -cne $setup.profileId -or
                            $manifest.profileRevision -cne $setup.profileRevision -or
                            (Compare-Object $manifestCapabilities $expectedIds -CaseSensitive)) {
                            throw "Package '$package' differs from the validated project setup."
                        }
                    }
                    if (-not $member) { continue }
                    if ($manifest.profileRevision -cne $binding.profileRevision -or
                        $manifest.agentId -cnotin @('codex', 'claude') -or
                        (!$standalone -and $selection -and $manifest.platformVersion -cne $selection.platformVersion)) {
                        throw "Package '$package' differs from the bound profile or selected platform."
                    }
                    [ordered]@{ manifest = $manifest; scripts = Join-Path $package 'project-binding/scripts'; repository = $member.repositoryRoot }
                })
                if (@($manifestRows | Group-Object { "$($_.manifest.profileId)/$($_.manifest.agentId)" } | Where-Object Count -GT 1).Count) {
                    throw 'Duplicate packages for the same project and agent.'
                }
                # Classify a uniform older standalone set only after validating every
                # receipt entry. Keep the installation broken until the owner updates it.
                if ($standalone -and $manifestRows.Count) {
                    $versions = @($manifestRows | ForEach-Object { [string]$_.manifest.platformVersion } | Sort-Object -Unique)
                    if ($versions.Count -ne 1 -or !$versions[0]) { throw 'The installed adapter versions are inconsistent.' }
                    if ($versions[0] -cne $selection.platformVersion) {
                        if ([version]$versions[0] -ge [version]$selection.platformVersion) {
                            throw 'The installed adapters do not match the selected platform.'
                        }
                        $checks.packages = @{ state='broken'; status='installed_platform_older'
                            installedVersion=$versions[0]; runtimeVersion=$selection.platformVersion
                            message="Installed VAW $($versions[0]) is older than the selected runtime $($selection.platformVersion)." }
                        $manifestRows = @()
                    }
                } elseif (-not $selection) {
                    $checks.packages = @{ state = 'present'; status = 'invoked_package_no_selected_inventory'; matching = $manifestRows.Count }
                } elseif (-not $manifestRows.Count) {
                    $checks.packages = @{ state = 'broken'; status = 'no_package_for_target' }
                }
            } catch {
                $checks.packages = @{ state = 'broken'; status = 'package_invalid'; message = $_.Exception.Message }
                $manifestRows = @()
            }
        }
        if ($manifestRows.Count) {
            $catalogs = @(foreach ($row in $manifestRows) {
                Read-SkillCatalog $row.scripts $row.repository $row.manifest.profileId $row.manifest.agentId
            })
            $checks.skills = if (@($catalogs | Where-Object { -not $_.complete }).Count) {
                @{ state = 'broken'; status = 'catalog_incomplete'; catalogs = $catalogs }
            } else { @{ state = 'working'; status = 'catalogs_read'; catalogs = $catalogs } }
        }
    }

    if ($selection) {
        if (-not $selection['baseline']) {
            $checks.baseline = @{ state = 'inactive'; status = 'no_baseline_selection' }
        } elseif ($canResolve) {
            try {
                if ((File-Sha256 $selection.baseline.PolicyPath) -cne $selection.baseline['PolicySha256']) {
                    throw 'The baseline policy differs from the selected hash.'
                }
                $baseline = Read-Check (Join-Path $scripts 'baseline.ps1') @{
                    Action = 'status'; PolicyPath = $selection.baseline.PolicyPath; LocationsPath = $selection.baseline.LocationsPath
                }
                $checks.baseline = switch ($baseline.status) {
                    'active' {
                        @{ state = 'working'; status = 'active'; generation = $baseline.generation; snapshotId = $baseline.snapshotId
                            propagation = $baseline['propagation']; freshness = $baseline['freshness'] }
                    }
                    'uninitialized' { @{ state = 'inactive'; status = 'uninitialized' } }
                    default { @{ state = 'broken'; status = $baseline.status; message = $baseline['message'] } }
                }
            } catch { $checks.baseline = @{ state = 'broken'; status = 'policy_unreadable_or_changed'; message = $_.Exception.Message } }
        }
    }

    if ($checks.binding.state -eq 'working') {
        $definitions = if ($selection) { Join-Path $scripts 'runtime' } else { $root }
        $catalog = Read-Map (Join-Path $definitions 'capabilities/registry.json')
        $declared = if ($scope -eq 'workspace') { $binding.capabilities } else {
            try {
                $composition = Read-Map $binding.compositionPath
                if ($composition.profileId -cne $binding.profileId -or $composition.profileRevision -cne $binding.profileRevision) {
                    throw 'The composition differs from the bound profile and revision.'
                }
                $composition.capabilities | ForEach-Object {
                    if ($_.id -ceq 'workspace-cleanup' -and $_.version -ceq '2' -and 'build-artifacts' -cin $catalog.capabilities.id) { 'build-artifacts/1' }
                    else { "$($_.id)/$($_.version)" }
                }
            } catch { $checks.composition = @{ state = 'broken'; status = 'composition_invalid'; message = $_.Exception.Message } }
        }
        $supported = @($catalog.capabilities | ForEach-Object { "$($_.id)/$($_.version)" })
        $unmatched = @($declared | Where-Object { $_ -cnotin $supported -and $_ -cne 'workspace-deployment/1' })
        $capabilities = @(foreach ($item in $catalog.capabilities) {
            if ($checks.Contains('composition')) { break }
            $key = "$($item.id)/$($item.version)"
            $enabled = $key -cin $declared
            if ($item.id -ceq 'installation-check' -and -not $enabled) { continue }
            $component = switch ($item.id) {
                'project-binding' { $checks.binding }
                'skill-discovery' { $checks.skills }
                'baseline-management' { $checks.baseline }
            }
            [ordered]@{ capability = $key; selection = $(if ($enabled) { 'active' } else { 'inactive' })
                health = $(if ($enabled -and $component) { $component.state } else { 'not_checked' }) }
        })
        foreach ($unknown in $unmatched) {
            $capabilities += [ordered]@{ capability = $unknown; selection = 'active'; health = 'broken' }
        }
        if ($unmatched.Count) { $checks.composition = @{ state = 'broken'; status = 'unsupported_capability'; items = $unmatched } }
    }

    if ($resolved) {
        $context.identity = @{ id=$resolved.id; registered=$resolved.registered; ownerId=$resolved['ownerId']
            packageOwner=$resolved.packageOwner; identityState=$resolved['identityState']; reasons=$resolved.reasons
            rules=$resolved.rules; skillsEnabled=$resolved.skillsEnabled; paused=$resolved.paused }
        if ($resolved.paused) { $checks.lifecycle = @{ state='paused'; status='paused' } }
        if (!$resolved.skillsEnabled) { $checks.exposure = @{ state='attention'; status='skills_disabled' } }
    }
    $states = @($checks.Values | ForEach-Object state)
    $status = if ('broken' -in $states) { 'broken' }
        elseif ('paused' -in $states) { 'paused' }
        elseif ('attention' -in $states -or ($selection -and -not $canResolve -and $checks.installation.status -ne 'retained')) { 'attention' }
        elseif ($checks.binding.state -eq 'working') { 'working' }
        else { 'inactive' }
    [ordered]@{ contractId = 'void.installation-check/1'; status = $status; scope = $scope
        target = $target; context = $context; checks = $checks; capabilities = $capabilities } | ConvertTo-Json -Depth 32
    exit @{ working = 0; inactive = 4; attention = 10; broken = 11; paused = 13 }[$status]
} catch {
    [ordered]@{ contractId = 'void.installation-check/1'; status = 'tool_error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
}
