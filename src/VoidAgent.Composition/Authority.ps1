#Requires -Version 7.3

# These observations belong to the local preview. Never serialize the returned
# object as a portable definition. In particular, sourceCommit identifies VAW.
function Get-CompositionGitState {
    param([string]$Root)
    $head = & git --no-optional-locks --no-lazy-fetch -C $Root rev-parse --verify 'HEAD^{commit}' 2>$null
    if ($LASTEXITCODE -or $head -cnotmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$') { throw 'Missing repository commit.' }
    $changes = @(& git --no-optional-locks --no-lazy-fetch -c core.fsmonitor=false -C $Root status --porcelain=v1 --untracked-files=all 2>$null)
    if ($LASTEXITCODE) { throw 'Cannot inspect repository changes.' }
    [pscustomobject]@{
        Commit = $head
        Dirty = [bool]$changes.Count
        TrackedChanges = @($changes -cnotmatch '^\?\? ').Count
        Untracked = @($changes -cmatch '^\?\? ').Count
    }
}

function Get-CompositionGovernanceHistory {
    param([string]$Governance, [string]$DefinitionPath)
    if (!(Test-Path -LiteralPath (Join-Path $Governance '.git'))) {
        return [pscustomobject]@{ Status='absent' }
    }
    # A local governance repository is historical evidence only. Its HEAD may
    # be missing the definition, be on an older schema or have no commits.
    try {
        $state = Get-CompositionGitState $Governance
        $relative = [IO.Path]::GetRelativePath($Governance, $DefinitionPath).Replace('\','/')
        $json = & git --no-optional-locks --no-lazy-fetch -C $Governance show "$($state.Commit):$relative" 2>$null
        if ($LASTEXITCODE) { throw 'No definition at the recorded revision.' }
        $record = $json -join "`n" | ConvertFrom-Json
        [pscustomobject]@{
            Status='observed'; Git=$state; Id=$record.id; Revision=$record.revision
            PlatformVersion=$record.platformVersion; ProfileRevision=$record.profileRevision
        }
    } catch { [pscustomobject]@{ Status='unavailable' } }
}

function Get-CompositionAuthority {
    <#
    .SYNOPSIS
    Inspects an installed workspace, without registration, repair or checkout changes.
    .DESCRIPTION
    Resolves the local owner, binding and package projections against the active
    definition. Fingerprint is private, for comparing observations on this machine.
    It excludes Git history in governance and never qualifies product artifacts.
    Use FullInventory to additionally check every selected adapter file. Bridge
    membership is only the set of potential routes, never an invitation or grant.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$RuntimeRoot,
        [switch]$FullInventory
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    if (![IO.Path]::IsPathFullyQualified($Root) -or ![IO.Path]::IsPathFullyQualified($RuntimeRoot)) {
        throw 'Expected absolute workspace and runtime roots.'
    }
    $Root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
    $RuntimeRoot = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($RuntimeRoot))
    $modules = Split-Path -Parent $PSScriptRoot
    . (Join-Path $modules 'VoidAgent.Filesystem/Storage.ps1')
    Assert-PlainGenerationPath $Root
    Assert-PlainGenerationPath $RuntimeRoot
    $activation = Import-Module (Join-Path $modules 'VoidAgent.Activation/VoidAgent.Activation.psm1') -Scope Local -PassThru
    Import-Module (Join-Path $modules 'VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Scope Local
    Import-Module (Join-Path $modules 'VoidAgent.Binding/VoidAgent.Binding.psm1') -Scope Local
    Import-Module (Join-Path $modules 'VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -Scope Local

    $pins = [ordered]@{}
    function Add-AuthorityPin([string]$Path, [string]$Expected) {
        if (![IO.Path]::IsPathFullyQualified($Path)) { throw 'Expected an absolute authority path.' }
        Assert-PlainGenerationPath $Path
        $hash = Get-VoidAgentFileHash -Path $Path
        if (($PSBoundParameters.ContainsKey('Expected') -and $Expected -ine $hash) -or
            ($pins.Contains($Path) -and $pins[$Path] -cne $hash)) { throw "Composition authority changed at '$Path'." }
        $pins[$Path] = $hash
    }

    $state = Get-VawProjectState $Root
    $governance = Join-Path $Root '.governance'
    $locator = Join-Path $state 'activation.json'
    $registry = Get-VawStateDirectory $RuntimeRoot Registry
    Add-AuthorityPin (Join-Path $RuntimeRoot 'version.json')
    Add-AuthorityPin (Join-Path $registry 'activations.json')
    Add-AuthorityPin $locator
    $selection = [IO.File]::ReadAllText($locator) | ConvertFrom-Json -AsHashtable
    $owner = Get-VoidAgentLocalActivation -InfrastructureRoot $RuntimeRoot -Id $selection.id
    if ($owner.status -cne 'resolved' -or $owner.type -cne 'workspace' -or !$owner.installedSelection -or
        !$owner.root.Equals($Root,$comparison) -or !$owner.activationPath.Equals($locator,$comparison) -or
        $selection.schemaVersion -ne 1 -or $selection.type -cne 'workspace' -or $selection.id -cne $owner.id) {
        throw 'The activation registry and installed workspace disagree.'
    }
    $edition = $selection.artifactEdition
    if ($edition -cnotmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*$') { throw 'Invalid selected edition.' }
    $generation = Join-Path (Get-VawStateDirectory $RuntimeRoot Selection) "deployments/$edition"
    $inventoryFile = Join-Path $generation 'package-inventory.json'
    if ($inventoryFile -cne $selection.packageInventoryPath) { throw 'The inventory belongs to another generation.' }
    Add-AuthorityPin $inventoryFile $selection.packageInventorySha256
    $inventory = [IO.File]::ReadAllText($inventoryFile) | ConvertFrom-Json -AsHashtable
    if (!$selection.packages.Count -or (Compare-Object @($selection.packages) @($inventory.roots) -CaseSensitive)) {
        throw 'Selected package roots differ from the pinned inventory.'
    }
    foreach ($package in $selection.packages) {
        $relative = [IO.Path]::GetRelativePath($generation,$package).Replace('\','/')
        if ($relative -cnotmatch '^packages/([a-z0-9][a-z0-9-]*)/(codex|claude)$' -or
            $package -cne (Join-Path $generation $relative)) { throw 'Invalid selected package root.' }
        $profileId, $agentId = $Matches[1], $Matches[2]
        $manifest = Join-Path $package 'void-package.json'
        $entry = Join-Path $package 'project-binding/runtime.json'
        Add-AuthorityPin $manifest $inventory.files[$manifest]
        Add-AuthorityPin $entry $inventory.files[$entry]
        $declared = (Read-VoidAgentJsonFile $manifest).Value
        $command = (Read-VoidAgentJsonFile $entry).Value
        if ($declared.profileId -cne $profileId -or $declared.agentId -cne $agentId -or
            $declared.workplace.id -cne $selection.workplaceId -or 'worktree-closure' -in $declared.capabilities.id -or
            $command.profileId -cne $profileId -or $command.sourceRoot -ine $RuntimeRoot -or
            $command.commandRoot -ine (Split-Path -Parent $entry) -or $command.bindingsPath -ine $selection.bindingsPath -or
            $command.profileRevision -cne $selection.profileRevision -or $command.platformVersion -cne $selection.platformVersion) {
            throw 'Selected adapter identity or routing changed.'
        }
    }
    if ($FullInventory) {
        $null = & $activation { param($target,$selected) Test-AdapterInventory $target $selected $null } $owner $selection
    }

    Add-AuthorityPin $selection.bindingsPath
    Add-AuthorityPin (Get-VoidAgentWorkplaceBindingsPath $selection.bindingsPath)
    $catalog = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $RuntimeRoot -Path $Root)
    $options = @{
        WorkplacePath=$Root; BindingsPath=$selection.bindingsPath; PackageRoot=$selection.packages
        ProfilesPath=(Join-Path $governance 'profiles'); WorkplacesPath=(Join-Path $governance 'workplaces')
        CompatibilityScope='All'
    }
    $binding = Resolve-VoidAgentWorkplaceBinding @options
    if ($binding.status -cne 'workplace_bound' -or !$binding.packages.checked -or
        $binding.workplaceId -cne $selection.workplaceId -or $binding.workplaceRevision -cne $selection.workplaceRevision -or
        $binding.platformVersion -cne $selection.platformVersion -or $binding.profileRevision -cne $selection.profileRevision -or
        $binding.members.Count * 2 -ne $selection.packages.Count -or
        @($catalog | Where-Object status -CNE 'resolved').Count -or $catalog.Count -ne $binding.members.Count + 1) {
        throw "Workspace, registration or adapter alignment failed ($($binding.status))."
    }
    Add-AuthorityPin $binding.definitionPath
    $workplace = (Read-VoidAgentJsonFile $binding.definitionPath).Value
    $definitions = @($binding.definitionPath)
    if ($binding.PSObject.Properties['governance']) {
        Add-AuthorityPin $binding.definitionPath $binding.governance.definitionSha256
        foreach ($authority in $binding.governance.authority) { Add-AuthorityPin $authority.path }
    }
    if ($selection['policySource']) {
        Add-AuthorityPin (Resolve-VoidAgentContainedPath $governance $selection.policySource) $selection.policySha256
    }

    $documents = [ordered]@{}
    $members = @(foreach ($member in $binding.members) {
        $id = $member.profileId
        $checkout = $member.repositoryRoot
        $rows = @($catalog | Where-Object { $_['profileId'] -ceq $id -and $_.root.Equals($checkout,$comparison) })
        if ($rows.Count -ne 1 -or $rows[0].ownerId -cne $owner.id -or $rows[0].packageOwner -cne $owner.id -or
            $rows[0].setup -cne 'workspace' -or !$rows[0].selectionPath.Equals($locator,$comparison) -or
            ![IO.Path]::GetDirectoryName($checkout).Equals($Root,$comparison)) { throw "Ambiguous owner for '$id'." }
        $row = $rows[0]
        if ($row.registered) { Add-AuthorityPin $row.activationPath }
        $profile = (Read-VoidAgentJsonFile $member.profilePath).Value
        $directory = Split-Path -Parent $member.profilePath
        $paths = @($member.profilePath, (Resolve-VoidAgentContainedPath $directory $profile.composition),
            (Resolve-VoidAgentContainedPath $directory $profile.adapterRegistry))
        if ($row.identityState -ceq 'verified') { Add-AuthorityPin (Join-Path $checkout '.governance/profile.json') }
        foreach ($file in $paths) {
            Add-AuthorityPin $file
            if ($row.identityState -ceq 'verified') {
                Add-AuthorityPin (Join-Path $RuntimeRoot ([IO.Path]::GetRelativePath($governance,$file))) $pins[$file]
            }
        }
        $definitions += $paths
        $documents[$id] = [pscustomobject]@{ Registration=$row.id; Authority=$profile.authority; Routes=@($profile.routes.id) }
        # Identity was derived from the configured fetch URL by project binding.
        # Only hosted identities with plain path segments have an HTTPS projection.
        $urls = @(& git --no-optional-locks -C $checkout remote get-url --all $member.remoteName 2>$null)
        if ($LASTEXITCODE -or $urls.Count -ne 1 -or (ConvertTo-VoidAgentRemoteIdentity $urls[0]) -cne $member.remoteIdentity) {
            throw "Ambiguous or changed remote for '$id'."
        }
        if ($member.remoteIdentity -cnotmatch '^remote:([a-z0-9.-]+(?::[0-9]+)?(?:/[a-zA-Z0-9._-]+){2,})$' -or
            $Matches[1] -match '/\.{1,2}(/|$)') { throw "Unsupported portable remote identity for '$id'." }
        $remote = "https://$($Matches[1]).git"
        if ((ConvertTo-VoidAgentRemoteIdentity $remote) -cne $member.remoteIdentity) { throw 'Remote identity did not round-trip.' }
        $git = Get-CompositionGitState $checkout
        [pscustomobject]@{
            Id=$id; Root=$checkout; Folder=[IO.Path]::GetFileName($checkout)
            Remote=$remote; Commit=$git.Commit; Dirty=$git.Dirty
        }
    })
    foreach ($package in $selection.packages) {
        $bundle = Join-Path $package 'project-binding/scripts/runtime'
        foreach ($file in $definitions) {
            $copy = Join-Path $bundle ([IO.Path]::GetRelativePath($governance,$file))
            if ($inventory.files[$copy] -ine $pins[$file]) { throw 'Installed and active definitions diverged.' }
            Add-AuthorityPin $copy $pins[$file]
        }
    }

    $baseline = [ordered]@{ Status='not_selected'; ProductQualification='not_checked' }
    if ($selection['baseline']) {
        $selected = $selection.baseline
        Add-AuthorityPin $selected.PolicyPath $selected.PolicySha256
        Add-AuthorityPin $selected.LocationsPath
        if ($selected['propagation']) { Add-AuthorityPin $selected.propagation.PlanPath $selected.propagation.PlanSha256 }
        $baseline.Status = 'policy_pinned'
        $baseline.PolicySha256 = $selected.PolicySha256
    }
    $deployment = Get-VoidAgentDeploymentBinding -InfrastructureRoot $RuntimeRoot -Path $Root -Catalog $catalog
    if ($deployment.state -ceq 'stale') { throw 'Deployment membership needs review.' }
    if ($deployment.state -ceq 'bound') {
        Add-AuthorityPin (Join-Path $registry "deployment/$($owner.id).json")
        $policy = Join-Path $state 'deployment-config/policy.json'
        if ([IO.File]::Exists($policy)) {
            Add-AuthorityPin $policy
            $deployment.policySha256 = $pins[$policy]
        }
    }

    # The read takes no writer locks. Reject an inconsistent observation and
    # expose a private digest for a second inspection before any downstream use.
    foreach ($file in @($pins.Keys)) { Add-AuthorityPin $file $pins[$file] }
    $observation = [ordered]@{ Files=$pins; Members=$members }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($observation | ConvertTo-Json -Compress -Depth 8))
    [pscustomobject]@{
        Workplace=$workplace; Members=$members; ActivationId=$owner.id
        Fingerprint=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        GovernanceHistory=(Get-CompositionGovernanceHistory $governance $binding.definitionPath)
        Documents=$documents; Baseline=$baseline; Deployment=$deployment
        Bridge=[pscustomobject]@{ Owner=$owner.id; PotentialMembers=@($members.Id); Invitation='not_checked' }
        Packages=[pscustomobject]@{
            Count=$selection.packages.Count; SourceCommit=$selection.sourceCommit
            InventorySha256=$selection.packageInventorySha256; FullInventory=[bool]$FullInventory
        }
    }
}
