# Compare a standalone receipt with the matching profile in this runtime.
# Keep the original project selection and per-agent exclusions. A catalog entry
# outside this profile is not an invitation to edit the owner's composition.
function Get-SetupUpdateChoices($Receipt, $Foundation, $Review) {
    $previous = @{}
    foreach ($row in $Receipt.capabilities) {
        if (!$row.id -or $previous.ContainsKey($row.id) -or $row.selected -isnot [bool]) {
            throw 'The previous capability selection is incomplete or ambiguous.'
        }
        $previous[$row.id] = $row
    }
    $approved = @{}
    foreach ($row in $Foundation.capabilities) { $approved[$row.id] = $row }
    $priorCleanup = $previous['workspace-cleanup']
    if ($priorCleanup -and $previous.ContainsKey('build-artifacts')) {
        throw 'The receipt contains conflicting artifact selections.'
    }
    $required = @(Get-VoidAgentRequiredProjectCapabilities)
    $retired = @((Get-SetupRetirementCatalog).capabilities | ForEach-Object id)
    $catalog = Get-SetupCatalog $Foundation
    $selection = [Collections.Generic.List[string]]::new()
    foreach ($id in @($previous.Keys) + @($approved.Keys) | Sort-Object -Unique) {
        $old = $previous[$id]
        if ($old -and !$old.selected) { continue }
        # A renamed capability must not turn a previous opt-out into a default opt-in.
        if ($id -ceq 'build-artifacts' -and $priorCleanup -and !$priorCleanup.selected) { continue }
        $current = $approved[$id]
        $state = $catalog.capabilities | Where-Object { $_.id -ceq $id -and $_.version -ceq $current.version }
        if (!$current -or $id -cin $retired) {
            if ($old) {
                $Review.removed += @{id=$id; title=$id; version=$old.version
                    reason=$(if ($id -cin $retired) { 'Retired from this runtime.' } else { 'No longer in this profile.' })}
            }
            continue
        }
        $row = @{id=$id; version=$current.version; title=$id; required=$id -cin $required}
        if ($old) {
            if ($old.version -cne $current.version) {
                $row.oldVersion = $old.version
                $Review.changed += $row
            } else { $Review.retained += $row }
            $selection.Add($id)
        } else {
            $row.eligible = $state.state -ceq 'available'
            $row.reason = $state.reason
            $row.selected = $row.eligible -and ($row.required -or !$request.Contains('additions') -or $id -cin $request.additions)
            if ($row.selected) { $selection.Add($id) }
            $Review.added += $row
        }
    }
    if ($request.Contains('additions')) {
        $selected = @($Review.added | Where-Object selected | ForEach-Object id)
        if ($request.additions -isnot [array] -or (Compare-Object $selected $request.additions -CaseSensitive)) {
            throw 'Select only the new available capabilities and keep all requirements.'
        }
    }
    if (@($required | Where-Object { $_ -cnotin $selection }).Count) { throw 'A required capability is unavailable.' }
    $selection.ToArray()
}

function Get-SetupWorkspaceAdapterReview($Target, $Review) {
    if ($request.apply) { throw 'Workspace adapter changes require an exact plan in the source CLI. Setup can only check them.' }
    if (!$Target.installedSelection -or $Target.ownerId -or $Target.packageOwner -cne $Target.id) {
        throw 'This workspace has no shared adapter selection. Review its project registrations.'
    }
    $command = Join-Path $runtime 'vaw.ps1'
    if (!(Get-Command -Name $command -CommandType ExternalScript).Parameters.ContainsKey('AdaptersOnly')) {
        throw 'Select a VAW source runtime that supports workspace adapter checks.'
    }
    # Use the same read-only lifecycle check as the CLI. No update token or apply
    # request is ever produced for a workspace, even when an update is available.
    $check = Invoke-Vaw 'scripts/lifecycle.ps1' @{Verb='update'; Id=$Target.id; AdaptersOnly=$true; Check=$true}
    if ($check.status -ceq 'error') { throw $check.message }
    if ($check.status -cnotin 'up_to_date','blocked','update_available' -or
        $check.id -cne $Target.id -or $check.root -ine $Target.root) {
        throw 'The adapter check did not match the selected workspace. Refresh Installations.'
    }
    $Review.workspaceCheck = $check.status
    $Review.checkCommand = "& '$($command.Replace("'","''"))' update -Id '$($Target.id)' -AdaptersOnly -Check"
    $Review.status = switch ($check.status) {
        'up_to_date' { 'current' }
        'update_available' { 'review' }
        'blocked' { 'blocked' }
    }
    $Review.reason = @(
        'The workspace updates Codex and Claude adapters together for all members. Setup is read-only for this operation.'
        if ($check.retirements) {
            "Retires workspace-deployment/1 and void-workspace-deployment in $($check.retirements.Count) packages. The previous generation stays available for rollback."
        }
        if ($check.replacements) {
            "Moves $($check.replacements.Count) packages from workspace-cleanup/2 to build-artifacts/1. Root grants stay unchanged."
        }
        if ($check.from.sourceCommit -and $check.to.sourceCommit) {
            "Installed revision  $($check.from.sourceCommit)"
            "Source revision  $($check.to.sourceCommit)"
        }
        foreach ($issue in $check.blockers) { "Blocked  ·  $issue" }
        foreach ($warning in $check.warnings) { "Warning  ·  $warning" }
        if ($check.status -ceq 'update_available') { 'Use PowerShell 7 to check again and review the exact plan before applying.' }
    ) -join "`n"
    return $Review
}

function Invoke-SetupUpdate {
    if (!$request.path -or $request.apply -isnot [bool]) { throw 'Specify the installation path and an explicit apply flag.' }
    if ($request.apply -and (!$request.Contains('additions') -or $request.token -cnotmatch '^[A-F0-9]{64}$')) {
        throw 'Review the exact adapter selection before applying an update.'
    }
    $review = [ordered]@{
        status='blocked'; canApply=$false; reason=''; token=''; fromVersion=''
        toVersion=(Read-SetupCatalogJson (Join-Path $runtime 'version.json')).version
        agents=@(); added=@(); removed=@(); changed=@(); retained=@()
    }
    try {
        $target = Resolve-Installation
        if ($target.type -cne 'project' -or $target.ownerId -or $target.packageOwner -cne $target.id -or $target.installedSelection) {
            if ($target.selectionPath) { $review.fromVersion = (Read-SetupCatalogJson $target.selectionPath).platformVersion }
            if ($target.type -ceq 'workspace') { return Get-SetupWorkspaceAdapterReview $target $review }
            throw 'Review shared adapters on the workspace in Installations. Setup cannot update individual members.'
        }
        $state = Get-VawProjectState $target.root
        Assert-PlainGenerationPath (Join-Path $state 'project-setup.json')
        $receipt = Read-SetupProjectReceipt $target.root
        if ($receipt.status -cne 'completed' -or !$receipt.adapters.Count -or !$receipt.capabilities.Count -or
            $receipt.profileId -cnotmatch '^[a-z0-9][a-z0-9-]*$' -or $receipt.bindingKind -cnotin 'local','remote') {
            throw 'The standalone installation has no complete, validated adapter selection.'
        }
        $review.agents = @($receipt.adapters.Keys | Sort-Object)
        foreach ($agent in $review.agents) {
            $path = $receipt.adapters[$agent].destinationRoot
            if ($agent -cnotin 'codex','claude' -or ![IO.Path]::IsPathFullyQualified($path) -or
                [IO.Path]::GetRelativePath($target.root,$path).StartsWith('..') -or
                [IO.Path]::IsPathRooted([IO.Path]::GetRelativePath($target.root,$path))) {
                throw 'The installed adapter does not belong to the registered checkout.'
            }
            Assert-PlainGenerationPath (Join-Path $path 'void-package.json')
        }
        $packages = @(Get-SetupReceiptPackages $receipt)
        foreach ($package in $packages) { if ($package.warning) { throw $package.warning } }
        $review.fromVersion = Get-SetupPackageVersion $packages
        if (!$review.fromVersion -or ($receipt.platformVersion -and $receipt.platformVersion -cne $review.fromVersion)) {
            throw 'The installed adapter versions disagree. Inspect the installation before making changes.'
        }
        if ($review.fromVersion -ceq $review.toVersion) {
            $review.status = 'current'
            $review.reason = 'The installed adapters already match this platform version.'
            return $review
        }
        if ([version]$review.fromVersion -gt [version]$review.toVersion) { throw 'Setup cannot downgrade an installation.' }

        Import-Module (Join-Path $runtime 'src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1')
        Import-Module (Join-Path $runtime 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
        Import-Module (Join-Path $runtime 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1')
        $profile = Join-Path $runtime "profiles/$($receipt.profileId)/profile.json"
        Assert-PlainGenerationPath $profile
        $definition = Read-SetupCatalogJson $profile
        $composition = Resolve-VoidAgentContainedPath -Root (Split-Path -Parent $profile) -RelativePath $definition.composition
        $foundation = @{profileId=$receipt.profileId; profilePath=$profile; profileRevision=$definition.revision; repositoryRoot=$target.root
            capabilities=@(Get-VoidAgentCapabilityAvailability -CompositionPath $composition -HasGit -RemoteIdentity $receipt.remoteIdentity)}
        $selected = @(Get-SetupUpdateChoices $receipt $foundation $review)
        if ($target.identityState -cne 'verified' -or $state -ne (Join-Path $target.root '.governance/state')) {
            throw 'This legacy installation needs a verified project identity and current governance storage. Review only.'
        }
        if ($target.paused -or !$target.skillsEnabled) { throw 'Resume the installation and show skills before updating.' }
        if ($receipt.profileRevision -cne $definition.revision) { throw 'The bound profile revision changed. Review its binding separately.' }
        if (!(Get-Command Get-VoidAgentProjectUpdateToken -ErrorAction SilentlyContinue)) {
            throw 'This runtime lacks support for verified standalone updates. Select an updated runtime.'
        }
        Assert-SetupCapabilitiesSelectable $selected
        $intent = @{RepositoryPath=$target.root; ProfileId=$receipt.profileId; ProfileRevision=$receipt.profileRevision
            ProfilesPath=(Join-Path $runtime 'profiles'); BindingsPath=$receipt.bindingsPath
            Capability=$selected; ExcludedSkill=@($receipt.excludedSkills | Where-Object { $_ })}
        if ($receipt.bindingKind -ceq 'local') { $intent.Local = $true } else { $intent.RemoteName = $receipt.remoteName }
        $candidate = Get-VoidAgentProjectActivationPlan @intent
        foreach ($adapter in $candidate.adapters | Where-Object { $_.id -cin $review.agents }) {
            if (!$adapter.available) { throw "The '$($adapter.id)' candidate could not be validated. $($adapter.reason)" }
        }
        $token = Get-VoidAgentProjectUpdateToken -Plan $candidate -ActivationId $target.id -Adapter $review.agents
    } catch {
        $review.reason = $_.Exception.Message
        return $review
    }
    if (!$request.apply) {
        $review.status = 'review'
        $review.token = $token
        $review.canApply = $true
        $review.reason = 'Setup validates new adapter folders before switching the receipt. The previous folders and receipt are preserved.'
        return $review
    }
    if ($request.token -cne $token) { throw 'The installation or selection changed. Review the update again.' }
    $result = Invoke-VoidAgentProjectActivationPlan @intent -Adapter $review.agents -ActivationId $target.id -ReplaceAdapters -UpdateToken $token
    if ($result.status -cne 'completed') { throw 'The candidate adapters were not adopted.' }
    $destinations = @($result.adapters.Values | ForEach-Object destinationRoot)
    [ordered]@{status='completed'; id=$target.id; root=$target.root; fromVersion=$review.fromVersion; toVersion=$review.toVersion
        adapters=$destinations; previousReceipt=(Join-Path (Split-Path -Parent $destinations[0]) 'previous-receipt.json')}
}
