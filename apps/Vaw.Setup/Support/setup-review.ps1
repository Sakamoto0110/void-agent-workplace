function Read-SetupProjectReceipt([string]$Root) {
    $path = Join-Path (Get-VawProjectState $Root) 'project-setup.json'
    if (Test-Path -LiteralPath $path -PathType Leaf) { Read-SetupCatalogJson $path }
}

function Read-SetupReviewPackage([string]$Root, [string]$Agent, [string]$Profile, [string]$Revision) {
    try {
        if (![IO.Path]::IsPathFullyQualified($Root)) { throw 'The package directory is missing or relative.' }
        $manifest = Read-SetupCatalogJson (Join-Path $Root 'void-package.json')
        if ('worktree-closure' -cin $manifest.capabilities.id) { throw 'Retired package. Inspection is blocked.' }
        if ($manifest.agentId -cnotin 'codex','claude' -or ($Agent -and $manifest.agentId -cne $Agent) -or
            ($Profile -and $manifest.profileId -cne $Profile) -or ($Revision -and $manifest.profileRevision -cne $Revision) -or
            $manifest.profileId -cnotmatch '^[a-z0-9][a-z0-9-]*$' -or !$manifest.Contains('capabilities') -or !$manifest.Contains('skills')) {
            throw 'The package manifest does not match its recorded adapter and profile.'
        }
        @{root=$Root; manifest=$manifest}
    } catch {
        @{root=$Root; warning="Package '$Root': $($_.Exception.Message)"}
    }
}

function Get-SetupReceiptPackages($Receipt) {
    foreach ($agent in $Receipt.adapters.Keys) {
        $adapter = $Receipt.adapters[$agent]
        Read-SetupReviewPackage $adapter.destinationRoot $agent $Receipt.profileId $Receipt.profileRevision
    }
}

function Get-SetupPackageVersion($Packages) {
    $versions = @($Packages | ForEach-Object { $_.manifest.platformVersion } | Sort-Object -Unique)
    if ($versions.Count -eq 1 -and $versions[0] -and !@($Packages | Where-Object { !$_.manifest.platformVersion }).Count) { $versions[0] }
}

function Get-SetupStandaloneReviewMember([string]$Root, $Receipt) {
    $registration = Get-VoidAgentProjectActivation -RepositoryRoot $Root
    @{
        id=$(if ($registration) { $registration.id } else { Split-Path -Leaf $Root }); root=$Root
        profileId=$(if ($Receipt) { $Receipt.profileId } else { $registration.profileBinding.profileId })
        profileRevision=$(if ($Receipt) { $Receipt.profileRevision } else { $registration.profileBinding.profileRevision })
        packages=@(Get-SetupReceiptPackages $Receipt); receipt=$Receipt
        remoteName=$Receipt.remoteName; local=($Receipt.bindingKind -ceq 'local')
    }
}

function Get-SetupWorkspaceReviewMembers($Target, $Selection, $Warnings) {
    $packages = @(foreach ($root in $Selection.packages) { Read-SetupReviewPackage $root })
    if (!$packages.Count) {
        $verified = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $runtime -Path $Target.root |
            Where-Object { $_.ownerId -eq $Target.id -and $_.status -eq 'resolved' })
        foreach ($member in $verified) {
            Get-SetupStandaloneReviewMember $member.root (Read-SetupProjectReceipt $member.root)
        }
        return
    }

    foreach ($package in $packages | Where-Object warning) { $Warnings.Add($package.warning) }
    $valid = @($packages | Where-Object manifest)
    $bound = $null
    if ($valid.Count -and $Selection.bindingsPath) {
        $embedded = Join-Path $valid[0].root 'project-binding/scripts/runtime'
        $options = @{WorkplacePath=$Target.root; BindingsPath=$Selection.bindingsPath; CompatibilityScope='Common';InspectionRoot=$runtime;InspectionSelection=$Selection}
        foreach ($name in 'Profiles','Workplaces') {
            $folder = Join-Path $Target.governancePath $name.ToLowerInvariant()
            if (!(Test-Path -LiteralPath $folder -PathType Container)) { $folder = Join-Path $embedded $name.ToLowerInvariant() }
            $options[$name + 'Path'] = $folder
        }
        try {
            $bound = Resolve-VoidAgentWorkplaceBinding @options
            if ($bound.status -cne 'workplace_bound_scoped') { $Warnings.Add("Workspace binding: $($bound.status).") }
            foreach ($finding in $bound.findings) { $Warnings.Add($finding.message) }
        } catch { $Warnings.Add($_.Exception.Message) }
    }

    $profiles = @(@($valid.manifest.profileId) + @($bound.members.profileId) | Where-Object { $_ } | Sort-Object -Unique)
    foreach ($profile in $profiles) {
        $member = $bound.members | Where-Object profileId -CEQ $profile | Select-Object -First 1
        $selected = @($valid | Where-Object { $_.manifest.profileId -ceq $profile })
        @{
            id=$profile; root=$member.repositoryRoot; profileId=$profile
            profileRevision=$(if ($selected.Count) { $selected[0].manifest.profileRevision } else { $Selection.profileRevision })
            profilePath=$member.profilePath; remoteName=$member.remoteName; packages=$selected
            uncertain=($valid.Count -ne $packages.Count)
        }
    }
}

function Get-SetupReviewCatalog($Member, $Warnings) {
    $plan = $null
    if ($Member.profileId -and $Member.root) {
        try {
            $paths = @(
                foreach ($package in $Member.packages | Where-Object manifest) {
                    Join-Path $package.root "project-binding/scripts/runtime/profiles/$($Member.profileId)/profile.json"
                }
                if ($Member.profilePath) { $Member.profilePath }
                Join-Path $runtime "profiles/$($Member.profileId)/profile.json"
                Join-Path $Member.root ".governance/profiles/$($Member.profileId)/profile.json"
            )
            $file = $paths | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
            if (!$file) { throw "The configuration for profile '$($Member.profileId)' could not be found." }
            $profile = Read-SetupCatalogJson $file
            if ($profile.id -cne $Member.profileId -or ($Member.profileRevision -and $profile.revision -cne $Member.profileRevision)) {
                throw "The profile files do not match '$($Member.profileId)' revision $($Member.profileRevision)."
            }
            $git = Get-VoidAgentRepositoryContext -RepositoryPath $Member.root
            $remote = if (!$Member.local -and $Member.remoteName) { $git.Remotes | Where-Object Name -CEQ $Member.remoteName }
            if ($Member.remoteName -and (!$remote -or $remote.Identity -cnotin @($profile.acceptedRemoteIdentities))) {
                $Warnings.Add("Git remote '$($Member.remoteName)' no longer matches the selected profile.")
                $remote = $null
            }
            $composition = Resolve-VoidAgentContainedPath -Root (Split-Path -Parent $file) -RelativePath $profile.composition
            $plan = @{repositoryRoot=$Member.root; profilePath=$file; profileId=$profile.id; profileRevision=$profile.revision
                capabilities=@(Get-VoidAgentCapabilityAvailability -CompositionPath $composition -HasGit -RemoteIdentity $remote.Identity)}
            if ($Member.receipt -and (Test-Path -LiteralPath (Join-Path $runtime "profiles/$($Member.profileId)/profile.json"))) {
                $plan.profilesPath = Join-Path $runtime 'profiles'
                $plan.remoteIdentity = $remote.Identity
            }
            return Get-SetupCatalog $plan
        } catch { $Warnings.Add($_.Exception.Message) }
    }
    Get-SetupCatalog
}

function Get-SetupReviewRows($Member) {
    $warnings = [Collections.Generic.List[string]]::new()
    foreach ($package in $Member.packages | Where-Object warning) { $warnings.Add($package.warning) }
    if ($Member.receipt.failure) { $warnings.Add([string]$Member.receipt.failure) }
    $catalog = Get-SetupReviewCatalog $Member $warnings
    $valid = @($Member.packages | Where-Object manifest)
    $unknown = $Member.uncertain -or $valid.Count -ne @($Member.packages).Count
    $selectedCapabilities = @{}
    $selectedSkills = @{}
    foreach ($package in $valid) {
        $manifest = $package.manifest
        foreach ($capability in $manifest.capabilities) { $selectedCapabilities["$($capability.id)/$($capability.version)"] = $capability }
        foreach ($skill in $manifest.skills) { $selectedSkills["$($manifest.agentId)/$skill"] = @{agent=$manifest.agentId; name=$skill} }
    }
    $knownCapabilities = @{}
    foreach ($row in $catalog.capabilities) {
        $key = "$($row.id)/$($row.version)"
        $row.selection = if ($selectedCapabilities.ContainsKey($key)) { 'Enabled' } elseif ($unknown) { 'Unverified' } else { 'Disabled' }
        $knownCapabilities[$key] = $true
    }
    foreach ($key in $selectedCapabilities.Keys | Sort-Object) {
        if (!$knownCapabilities.ContainsKey($key)) {
            $catalog.capabilities += @{id=$selectedCapabilities[$key].id;version=$selectedCapabilities[$key].version;
                selection='Enabled';state='unavailable';reason='This installed version is outside the current catalog.'}
        }
    }
    $knownSkills = @{}
    foreach ($row in $catalog.skills) {
        $key = "$($row.agent)/$($row.name)"
        $row.selection = if ($selectedSkills.ContainsKey($key)) { 'Enabled' } elseif ($unknown) { 'Unverified' } else { 'Disabled' }
        $knownSkills[$key] = $true
    }
    foreach ($key in $selectedSkills.Keys | Sort-Object) {
        if (!$knownSkills.ContainsKey($key)) {
            $catalog.skills += @{agent=$selectedSkills[$key].agent;name=$selectedSkills[$key].name;
                selection='Enabled';state='unavailable';reason='This installed skill is outside the current catalog.'}
        }
    }
    if ($Member.root) {
        $effective = (Get-VoidAgentOwnerPolicy -RuntimeRoot $runtime -Path $Member.root).effective
        $life = Get-VoidAgentActivationRestrictions -RuntimeRoot $runtime -Path $Member.root
        foreach ($row in $catalog.skills) {
            $reasons = @(
                if ($life.paused) { 'Managed work paused' }
                if (!$life.skillsEnabled) { 'Skills hidden' }
                foreach ($rule in $effective) {
                    if ($rule -ieq "block$($row.agent)" -or $rule -ceq "hide/$($row.agent)/$($row.name)" -or
                        ($rule.StartsWith('deny/') -and $rule.Substring(5) -cin $row.capabilityIds)) { "Owner policy: $rule" }
                }
            )
            if ($reasons.Count) { $row.reason = (@($reasons) + @($row.reason | Where-Object { $_ })) -join ' · ' }
        }
        foreach ($row in $catalog.capabilities) {
            if ("deny/$($row.id)" -cin $effective) { $row.reason = "Owner policy excludes this capability. $($row.reason)" }
        }
    }
    $Member.version = Get-SetupPackageVersion $Member.packages
    $Member.capabilities = $catalog.capabilities
    $Member.skills = $catalog.skills
    $Member.warnings = @($warnings)
    $Member.adapters = @($valid | ForEach-Object { $_.manifest.agentId } | Sort-Object -Unique)
    if (!$legacy -and $Member.receipt.status -ceq 'completed' -and !$unknown -and $valid.Count) {
        $destinations = @{}
        foreach ($package in $valid) { $destinations[$package.manifest.agentId] = $package.root }
        $Member.edit = @{bindingsPath=$Member.receipt.bindingsPath; remoteName=$Member.receipt.remoteName;
            local=$Member.local; destinations=$destinations}
    }
    foreach ($key in 'packages','receipt','profilePath','local','remoteName','uncertain') { $Member.Remove($key) }
    $Member
}

function Get-SetupConfigurationReview($Target) {
    if ($Target.status -cne 'resolved') { throw 'Select an active registration.' }
    foreach ($module in 'Binding','Adapters','Filesystem','Workplace') {
        Import-Module (Join-Path $reader "src/VoidAgent.$module/VoidAgent.$module.psm1")
    }
    $warnings = [Collections.Generic.List[string]]::new()
    if ($Target.type -ceq 'workspace') {
        $selection = Read-SetupCatalogJson $Target.activationPath
        $members = @(Get-SetupWorkspaceReviewMembers $Target $selection $warnings)
    } else {
        $receipt = Read-SetupProjectReceipt $Target.root
        $members = @()
        if (!$receipt -and $Target.setup -eq 'workspace') {
            $workplace = Get-VoidAgentLocalActivation -InfrastructureRoot $runtime -Id $Target.ownerId
            $selection = Read-SetupCatalogJson $workplace.activationPath
            $members = @(Get-SetupWorkspaceReviewMembers $workplace $selection $warnings | Where-Object {
                $_.root -eq $Target.root -and $_.profileId -ceq $Target.profileId
            })
            if ($members.Count -ne 1) { throw 'The selected workspace no longer verifies this member. Refresh the list.' }
            $warnings.Add("Packages are managed by $($Target.ownerId). Use Policies for individual restrictions. Inspect deployments at the workspace level.")
        }
        if (!$members.Count) { $members = @(Get-SetupStandaloneReviewMember $Target.root $receipt) }
    }
    $restrictions = Get-VoidAgentActivationRestrictions -Path $Target.root -RuntimeRoot $runtime
    if ($restrictions.paused) { $warnings.Add('The installation is paused. Operations that change its configuration are blocked.') }
    if (!$restrictions.skillsEnabled) { $warnings.Add('Skills are disabled for this installation.') }
    @{status='configuration'; warnings=@($warnings); members=@($members | ForEach-Object { Get-SetupReviewRows $_ })}
}
