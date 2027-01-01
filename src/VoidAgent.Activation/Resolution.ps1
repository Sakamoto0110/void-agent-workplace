# A registration owns lifecycle actions. A workspace can supply the packages for a
# registered or unregistered member. Never change a lifecycle target to its parent.
function Get-ScopeMembers($Owner) {
    $selection = Read-ActivationMap $Owner.activationPath
    if (!$selection['bindingsPath']) {
        if ($Owner.installedSelection) { throw 'Workspace has no binding registry.' }
        return
    }
    Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Workplace/VoidAgent.Workplace.psm1')
    $options = @{ WorkplacePath=$Owner.root; BindingsPath=(Get-ActivationPath $selection.bindingsPath)
        CompatibilityScope='Common'; InspectionRoot=$Owner.infrastructureRoot }
    if ($Owner.installedSelection) { $options.InspectionSelection = $selection }
    foreach ($name in 'Profiles','Workplaces') {
        $folder = Join-Path $Owner.governancePath $name.ToLowerInvariant()
        if (!(Test-Path -LiteralPath $folder -PathType Container) -and $Owner.installedSelection) {
            $folder = Join-Path $selection.packages[0] "project-binding/scripts/runtime/$($name.ToLowerInvariant())"
        }
        $options[$name + 'Path'] = Get-ActivationPath $folder
    }
    $result = Resolve-VoidAgentWorkplaceBinding @options
    if ($result.status -cne 'workplace_bound_scoped' -or !$result.members.Count) {
        throw "Unverified workspace membership ($($result.status))."
    }
    $packages = @{}
    if ($Owner.installedSelection) {
        foreach ($path in $selection.packages) {
            $manifest = Read-ActivationMap (Join-Path $path 'void-package.json')
            if ('worktree-closure' -cin $manifest.capabilities.id -or $manifest.agentId -cnotin 'claude','codex' -or
                $manifest.profileId -cnotin $result.members.profileId -or $manifest.platformVersion -cne $selection.platformVersion -or
                $manifest.profileRevision -cne $selection.profileRevision) {
                throw 'Selected package does not match a current workspace member and platform.'
            }
            if (!$packages[$manifest.profileId]) { $packages[$manifest.profileId]=@() }
            if ($manifest.agentId -cin $packages[$manifest.profileId]) { throw 'Duplicate adapter for a workspace member.' }
            $packages[$manifest.profileId] += $manifest.agentId
        }
    }
    foreach ($member in $result.members) {
        if ($Owner.installedSelection -and !$packages[$member.profileId]) { throw 'A workspace member has no selected package.' }
        $root = Get-ActivationPath $member.repositoryRoot
        if (![IO.Path]::GetDirectoryName($root).Equals($Owner.root,$pathComparison) -or $member.profileId -cnotmatch $idPattern) {
            throw 'Workspace supplied a non-canonical member.'
        }
        @{root=$root; profileId=$member.profileId; owner=$Owner; adapters=$packages[$member.profileId]}
    }
}

function Get-VoidAgentScopeCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Path)
    $vaw = Get-ActivationPath $InfrastructureRoot
    $generation = Get-VawGenerationContext $vaw
    $index = Get-VoidAgentLocalActivation -InfrastructureRoot $vaw
    $rows = [Collections.Generic.List[hashtable]]::new()
    $claims = [Collections.Generic.List[hashtable]]::new()
    if ($Path) { $Path = Get-ActivationPath $Path }
    foreach ($item in $index.activations) {
        if ($Path) {
            $base = [IO.Path]::GetFullPath([IO.Path]::Combine($item.activationPath,'../../..'))
            if (!$base.Equals($Path,$pathComparison) -and !(Test-LifecycleDescendant $Path $base) -and
                !($item.type -eq 'project' -and [IO.Path]::GetDirectoryName($base).Equals($Path,$pathComparison))) { continue }
        }
        try {
            $row = Get-VoidAgentLocalActivation -InfrastructureRoot $vaw -Id $item.id
            $row.registered = $true
            if ($row.status -ceq 'resolved' -and $row.type -ceq 'workspace') {
                $members = @(Get-ScopeMembers $row)
                foreach ($member in $members) {
                    if (!$Path -or $member.root.Equals($Path,$pathComparison) -or $row.root.Equals($Path,$pathComparison)) { $claims.Add($member) }
                }
            }
        } catch {
            $row = $item
            $row.root = [IO.Path]::GetFullPath([IO.Path]::Combine($item.activationPath,'../../..'))
            $row.status = 'error'
            $row.message = $_.Exception.Message
        }
        $rows.Add($row)
    }
    foreach ($claim in $claims) {
        $matchesByPath = @($rows | Where-Object { $_['root'] -and $_.root.Equals($claim.root,$pathComparison) })
        if ($matchesByPath.Count -gt 1) {
            foreach ($match in $matchesByPath) { $match.status='error'; $match.message='Duplicate member registrations.' }
            continue
        }
        if ($matchesByPath.Count) {
            $row = $matchesByPath[0]
            if ($row['ownerId'] -or $row.type -cne 'project') {
                $row.status='error'; $row.message='Ambiguous membership.'; continue
            }
        } else {
            $row = @{type='project'; id=$claim.profileId; root=$claim.root; status='resolved'; registered=$false
                infrastructureRoot=$vaw; governancePath=(Join-Path $claim.root '.governance')}
            $rows.Add($row)
        }
        $row.ownerId = $claim.owner.id
        $row.ownerRoot = $claim.owner.root
        $row.profileId = $claim.profileId
        if ($claim.owner.installedSelection) {
            $row.packageOwner = $claim.owner.id
            $row.selectionPath = $claim.owner.activationPath
            $row.setup = 'workspace'
            $row.adapters = $claim.adapters
        }
    }
    foreach ($row in $rows) {
        if ($row.status -cne 'resolved') { continue }
        try {
            if ($row.type -ceq 'project') {
                if ($row['workspaceId']) {
                    $parent = @($rows | Where-Object id -CEQ $row.workspaceId)
                    if ($parent.Count -ne 1 -or $parent[0].status -cne 'resolved' -or $parent[0].type -cne 'workspace' -or
                        $parent[0].installedSelection -or $row['ownerId'] -or
                        ![IO.Path]::GetDirectoryName($row.root).Equals($parent[0].root,$pathComparison) -or
                        !(Test-Path -LiteralPath (Join-Path $row.root '.git'))) { throw 'Invalid workspace registration.' }
                    $row.ownerId=$parent[0].id
                    $row.ownerRoot=$parent[0].root
                }
                $state = Get-VawProjectState $row.root
                if (!$row.registered -and (Test-Path -LiteralPath (Join-Path $state 'activation.json'))) {
                    throw 'The member has an unregistered project locator. Reconcile its ownership first.'
                }
                $identity = Get-VoidAgentProjectIdentity -RepositoryRoot $row.root -InfrastructureRoot $vaw
                if ($identity) {
                    if (($row.registered -and $identity.id -cne $row.id) -or
                        ($row['profileId'] -and $identity.profileId -cne $row.profileId) -or
                        ($row['profileBinding'] -and $row.profileBinding.profileId -cnotin 'local-project','managed-project' -and
                            $identity.profileId -cne $row.profileBinding.profileId)) {
                        throw 'Project identity conflicts with the selected registration or binding.'
                    }
                    $row.id = $identity.id
                    $row.definitionId = $identity.profileId
                    $row.profileId = $identity.profileId
                    $row.identityState = 'verified'
                } elseif ($row.registered -and [IO.Path]::GetFileName($state) -ceq 'state') {
                    throw 'Missing project identity for a current registration.'
                } else { $row.identityState = 'legacy' }
                $receipt = Join-Path $state 'project-setup.json'
                if (Test-Path -LiteralPath $receipt -PathType Leaf) {
                    if ($row['packageOwner'] -or !$row.registered) { throw 'Conflicting project and workspace package authorities.' }
                    $setup = Read-ActivationMap $receipt
                    $row.setup = $setup['status']
                    if ($row['profileBinding'] -and ($setup.profileId -cne $row.profileBinding.profileId -or
                        $setup.profileRevision -cne $row.profileBinding.profileRevision)) {
                        throw 'The active package receipt differs from the selected profile binding.'
                    }
                    if ($identity -and $setup.profileId -cnotin 'local-project','managed-project' -and $identity.profileId -cne $setup.profileId) {
                        throw 'Standalone package and project profile differ.'
                    }
                    if ($generation.inspectionOnly) { $null = Test-VawStandaloneGeneration $row.root $generation.selectedVersion }
                    $row.profileId = $setup.profileId
                }
                foreach ($other in $rows) {
                    if ($other.status -ceq 'deleted' -and $row.registered -and !$row['ownerId']) { continue }
                    if ($other.type -ceq 'workspace' -and $other['root'] -and (Test-LifecycleDescendant $row.root $other.root) -and
                        ($other.status -cne 'resolved' -or ($other['installedSelection'] -and !$row['ownerId']))) {
                        throw 'Parent workspace could not verify this project.'
                    }
                }
            }
            if (!$row['packageOwner']) {
                $row.packageOwner = $row.id
                $row.selectionPath = $row['activationPath']
                if ($row['installedSelection']) { $row.setup = 'selected_packages' }
            }
            $restrictions = Get-VoidAgentActivationRestrictions -RuntimeRoot $vaw -Path $row.root
            $row.inspectionOnly = $generation.inspectionOnly
            $row.paused = $restrictions.paused
            $row.skillsEnabled = $restrictions.skillsEnabled
            $row.rules = (Get-VoidAgentOwnerPolicy -RuntimeRoot $vaw -Path $row.root).effective
            $row.reasons = @(
                if ($generation.inspectionOnly) { "Inspection only. Host $($generation.hostVersion) is reading generation $($generation.selectedVersion)." }
                if ($row.paused) { 'Installation paused' }
                if (!$row.skillsEnabled) { 'Skills hidden' }
                if (!$row['setup']) { 'No package selection' }
                if ($row['identityState'] -eq 'legacy') { 'Legacy member without project identity' }
                foreach ($rule in $row.rules) { "Owner policy: $rule" }
            )
        } catch { $row.status='error'; $row.message=$_.Exception.Message }
    }
    foreach ($group in ($rows | Group-Object id)) {
        if ($group.Count -gt 1) {
            foreach ($row in $group.Group) { $row.status='error'; $row.message='Ambiguous project identifier.' }
        }
    }
    $rows.ToArray()
}

function Resolve-VoidAgentScope {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path, [switch]$Optional)
    if (!$Id -and !$Path) { throw 'Specify a path or an installation ID.' }
    if ($Path) { $Path = Get-ActivationPath $Path }
    $rows = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $InfrastructureRoot -Path $Path)
    $found = @($rows | Where-Object {
        (!$Id -or $_.id -ceq $Id.ToLowerInvariant()) -and (!$Path -or ($_['root'] -and $_.root.Equals($Path,$pathComparison)))
    })
    if (!$found.Count -and $Optional -and !$rows.Count) { return }
    if ($found.Count -ne 1) { throw 'No unique registered installation or verified workspace member matches this request.' }
    $target = $found[0]
    if ($target.status -cne 'resolved') { throw "Scope '$($target.id)' is $($target.status). $($target['message'])" }
    return $target
}
