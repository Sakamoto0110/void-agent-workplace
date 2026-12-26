Set-StrictMode -Version Latest
$runtimeRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
foreach ($module in 'Filesystem','Contracts','Workplace','Binding','Baseline') {
    Import-Module (Join-Path $runtimeRoot "src/VoidAgent.$module/VoidAgent.$module.psm1")
}
. (Join-Path $PSScriptRoot 'Git.ps1')
. (Join-Path $PSScriptRoot 'Delivery.ps1')
. (Join-Path $PSScriptRoot 'Qualification.ps1')
. (Join-Path $PSScriptRoot 'ClosingPlan.ps1')

function Assert-DeployPath([string]$Path) {
    for ($part = [IO.DirectoryInfo]::new($Path); $part; $part = $part.Parent) {
        $item = Get-Item -LiteralPath $part.FullName -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Deployment may not use a linked path: '$($part.FullName)'."
        }
    }
}

function Read-DeployMap([string]$Path, [string]$Schema) {
    Assert-DeployPath $Path
    $file = Read-VoidAgentJsonFile -Path $Path
    if ($Schema -and !(Test-Json -Json $file.Text -SchemaFile (Join-Path $runtimeRoot "schemas/platform/$Schema.schema.json"))) {
        throw "Invalid deployment document: '$Path'."
    }
    return $file.Text | ConvertFrom-Json -AsHashtable
}

function Assert-DeploySelection($Document, [bool]$Inspection) {
    # Current workplace packages omit the historical capability. An explicit
    # declaration must still match the original contract even for inspection.
    $legacy = @($Document.capabilities | Where-Object id -EQ 'workspace-deployment')
    if ($Inspection -and !$legacy.Count) { return }
    if ($legacy.Count -ne 1 -or $legacy[0].id -cne 'workspace-deployment' -or $legacy[0].version -cne '1') {
        throw 'Expected exactly one workspace-deployment/1 selection.'
    }
}

function Assert-DeployInstalledPackage($Activation, $Package) {
    $path = $Package.path
    if ($path -notin @($Activation.packages) -or
        $Package.manifest.workplace.revision -cne $Activation.workplaceRevision) {
        throw 'Use a workspace deployment route from the active installation.'
    }
    $inventoryPath = $Activation.packageInventoryPath
    if (!$inventoryPath -or !$Activation.packageInventorySha256) { throw 'The selected deployment packages need a pinned inventory.' }
    Assert-DeployFiles @(@{path=$inventoryPath;sha256=$Activation.packageInventorySha256})
    $inventory = Read-DeployMap $inventoryPath
    if (Compare-Object @($inventory.roots) @($Activation.packages)) { throw 'Package roots differ from the selected inventory.' }
    Assert-DeployPath $path
    $prefix = $path.TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    $expected = @($inventory.files.Keys | Where-Object { $_.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) })
    $entries = @(Get-ChildItem -LiteralPath $path -Recurse -Force)
    if (@($entries | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) {
        throw 'A linked entry was found in the selected deployment package.'
    }
    $files = @($entries | Where-Object { !$_.PSIsContainer } | ForEach-Object FullName)
    if (!$expected.Count -or (Compare-Object $expected $files)) { throw 'Selected deployment package membership changed.' }
    foreach ($file in $files) {
        if ((Get-VoidAgentFileHash -Path $file) -cne $inventory.files[$file]) { throw "Selected package file changed: '$file'." }
    }
}

function Confirm-DeployCutoverSelection($Receipt) {
    $observed = Get-VoidAgentFileHash -Path $activationPath
    if ($observed -ceq $state.activationBefore) { return $observed }
    if ($Receipt['activationSha256'] -cne $observed) { throw 'Cutover did not verify the changed installation selection.' }
    $selected = Read-DeployMap $activationPath
    if ($selected.workplacePath -ne $workplace.workplacePath -or
        (Get-VoidAgentFileHash -Path $selected.baseline.PolicyPath) -cne $activation.baseline.PolicySha256 -or
        (Get-VoidAgentFileHash -Path $selected.baseline.LocationsPath) -cne $locationsPin.sha256 -or
        (Get-VoidAgentFileHash -Path $selected.baseline.propagation.PlanPath) -cne $propagation.PlanSha256) {
        throw 'The new installation changed the approved baseline or workplace authority.'
    }
    $newPackages = @(foreach ($package in $selected.packages) {
        Assert-DeployPath $package
        $manifest = (Read-VoidAgentJsonFile -Path (Join-Path $package 'void-package.json')).Value
        if (@($manifest.capabilities | Where-Object { $_.id -ceq 'workspace-deployment' -and $_.version -ceq '1' }).Count -ne 1) {
            throw "The selected package does not include the deployment contract: '$package'."
        }
        Assert-DeployInstalledPackage $selected @{path=$package;manifest=$manifest}
        @{path=$package;profileId=$manifest.profileId}
    })
    $primaryPackages = @($newPackages | Where-Object profileId -CEQ $policy.primaryProfileId)
    if (!$primaryPackages.Count) { throw 'The new installation does not provide a package for the primary project.' }
    $resolver = Join-Path $primaryPackages[0].path 'project-binding/scripts/resolve-workplace-binding.ps1'
    $binding = & $resolver -WorkplacePath $selected.workplacePath -BindingsPath $selected.bindingsPath -PackageRoot $selected.packages | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or $binding.status -cne 'workplace_bound' -or !$binding.packages.checked -or
        $binding.workplaceId -cne $state.workspaceId -or $binding.workplaceRevision -cne $selected.workplaceRevision) {
        throw 'The new installation did not resolve and verify the selected workplace.'
    }
    $newPolicy = @($binding.governance.authority | Where-Object role -CEQ 'workspaceDeployment')
    if ($newPolicy.Count -ne 1 -or (Get-VoidAgentFileHash -Path $newPolicy[0].path) -cne $state.policySha256) {
        throw 'The new installation selects a different deployment policy.'
    }
    foreach ($member in $members) {
        $newMember = @($binding.members | Where-Object profileId -CEQ $member.id)
        if ($newMember.Count -ne 1 -or $newMember[0].repositoryRoot -ne $member.root -or
            $newMember[0].remoteName -cne $member.remote -or
            $newMember[0].remoteIdentity -ine "remote:github.com/$($member.delivery.repository)") {
            throw "The new installation changed deployment authority for '$($member.id)'."
        }
    }
    if ((Get-VoidAgentFileHash -Path $activationPath) -cne $observed) { throw 'Installation selection changed during cutover verification.' }
    return $observed
}

function Save-DeployState {
    Write-VoidAgentJsonFile -Path $statePath -Value $state | Out-Null
}

function Get-DeployMembers($Workplace, $Policy, [switch]$ForDelivery) {
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $consumers = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($Policy.members.Count -ne @($Workplace.members).Count) { throw 'Deployment policy must cover every bound member.' }
    foreach ($definition in $Policy.members) {
        $id = $definition.profileId
        $bound = @($Workplace.members | Where-Object profileId -CEQ $id)
        if ($bound.Count -ne 1 -or $seen.Contains($id) -or !$consumers.Add($definition.consumerId)) {
            throw "Duplicate or unbound deployment member '$id'."
        }
        foreach ($dependency in $definition.dependsOn) {
            if (!$seen.Contains($dependency)) { throw "Deployment dependencies must precede '$id': '$dependency'." }
        }
        $null = $seen.Add($id)
        $profileRoot = Split-Path -Parent $bound[0].profilePath
        $profile = Read-DeployMap $bound[0].profilePath
        $composition = Read-DeployMap (Resolve-VoidAgentContainedPath -Root $profileRoot -RelativePath $profile.composition)
        Assert-DeploySelection $composition (!$ForDelivery)
        foreach ($capability in 'baseline-management','baseline-propagation') {
            if (@($composition.capabilities | Where-Object { $_.id -ceq $capability -and $_.version -ceq '1' }).Count -ne 1) {
                throw "Profile '$id' must select '$capability/1' for workspace deployment."
            }
        }
        $delivery = $definition.delivery
        if ($bound[0].remoteIdentity -ine "remote:github.com/$($delivery.repository)" -or $bound[0].remoteName -cne $delivery.remote) {
            throw "Incomplete or unbound workspace delivery authority for '$id'."
        }
        $root = [IO.Path]::GetFullPath($bound[0].repositoryRoot)
        $url = Get-DeployBoundUrl $root $delivery
        $pushUrl = Get-DeployBoundUrl $root $delivery -Push
        if ((Invoke-DeployGit $root @('check-ref-format','--branch',$delivery.base)) -cne $delivery.base) {
            throw "Invalid base branch for '$id'."
        }
        @{
            id=$id; consumer=$definition.consumerId; dependsOn=@($definition.dependsOn); root=$root
            baseBranch=$delivery.base; remote=$delivery.remote; url=$url; pushUrl=$pushUrl; delivery=$delivery
            postDeployment=$definition['postDeployment']
        }
    }
}

function Assert-DeployAuthority {
    Assert-DeployFiles $authorityFiles
    foreach ($member in $members) {
        if ((Get-DeployBoundUrl $member.root $member.delivery) -cne $member.url -or
            (Get-DeployBoundUrl $member.root $member.delivery -Push) -cne $member.pushUrl) {
            throw "Bound remote changed for '$($member.id)'."
        }
    }
}

function Assert-DeployGeneration {
    $current = Get-VoidAgentBaseline @baselinePaths
    if ($current.generation -ne $state.expectedGeneration -or $current.snapshotId -cne $state.previousSnapshot) {
        throw 'The active baseline changed. The deployment is superseded before cutover.'
    }
}

function Assert-DeployCoverage($Current, $Members) {
    foreach ($member in $Members) {
        $registered = @($Current.workspaces | Where-Object {
            $_.purpose -ceq 'current' -and $_.consumerId -ceq $member.consumer -and
            [IO.Path]::GetFullPath($_.root) -eq $member.root
        })
        if ($registered.Count -ne 1) { throw "Missing canonical current baseline registration for '$($member.id)'." }
    }
}

function Save-DeployPullResult($Item, $Result) {
    if ($Result.status -eq 'merged') {
        $Item.mergeCommit = $Result.mergeCommit
        Save-DeployState
    }
}

function Invoke-DeployDelivery {
    Assert-DeployAuthority
    Assert-DeployGeneration
    Assert-DeployFiles $state.candidate.evidence
    if ($state.phase -eq 'delivery') {
        foreach ($member in $members) {
            if ($state.projects[$member.id].topic) { Assert-DeployBranchRetention $member }
        }
        foreach ($member in $members) {
            $item = $state.projects[$member.id]
            if (!$item.topic -or $item.delivered) { continue }
            Assert-DeployRefs
            $published = Publish-DeployTopic $member $item
            $item.delivered = $true
            $item.pr = $published.number
            Save-DeployState
        }
        $state.phase = 'integration'
        Save-DeployState
    }
    $pending = [ordered]@{}
    foreach ($member in $members) {
        $item = $state.projects[$member.id]
        if (!$item.topic) { continue }
        $observation = Get-DeployMergeResult $member $item
        Save-DeployPullResult $item $observation
        if ($observation.status -cnotin 'ready','merged') { $pending[$member.id] = $observation.status }
    }
    if ($pending.Count) {
        $state.pending = $pending
        Save-DeployState
        return $false
    }
    foreach ($member in $members) {
        $item = $state.projects[$member.id]
        if (!$item.topic -or $item.mergeCommit) { continue }
        Assert-DeployAuthority
        Assert-DeployGeneration
        Assert-DeployFiles $state.candidate.evidence
        Assert-DeployRefs
        $merged = Get-DeployMergeResult $member $item -Merge
        Save-DeployPullResult $item $merged
        if ($merged.status -ne 'merged') {
            $pending[$member.id] = $merged.status
            $state.pending = $pending
            Save-DeployState
            return $false
        }
    }
    $state.pending = $null
    $state.phase = 'synchronization'
    Save-DeployState
    return $true
}

function Invoke-VoidAgentWorkspaceDeployment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('run','status','cleanup-plan','requalify','cancel')][string]$Action,
        [Parameter(Mandatory)][string]$ActivationPath,
        [string]$RequestPath,
        [ValidatePattern('^[a-z0-9][a-z0-9_-]{0,79}$')][string]$DeploymentId,
        [string]$RequestedRepositoryPath,
        [Parameter(Mandatory)][string]$ProfilesPath,
        [Parameter(Mandatory)][string]$WorkplacesPath,
        $InstalledPackage
    )
    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $false
    $readOnly = $Action -in 'status','cleanup-plan'
    $deploymentHeld = Test-VoidAgentCapabilityFreeze -Capability 'workspace-deployment' -RuntimeRoot $runtimeRoot
    if (!$readOnly -and $deploymentHeld) {
        throw 'Workspace deployment mutations are held by the owner.'
    }
    $activationPath = [IO.Path]::GetFullPath($ActivationPath)
    $activation = Read-DeployMap $activationPath
    $bindingsPath = $activation.bindingsPath
    if (!$bindingsPath -or !$activation.workplacePath) { throw 'The activation must identify the workplace and its binding registry.' }
    if (!$readOnly -and $activation['infrastructureRoot']) {
        Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Activation/VoidAgent.Activation.psm1')
        Assert-VoidAgentActivationAllowsWork -Path $activation.workplacePath -RuntimeRoot $activation.infrastructureRoot
    }
    if ($InstalledPackage) {
        Assert-DeploySelection $InstalledPackage.manifest $readOnly
        Assert-DeployInstalledPackage $activation $InstalledPackage
    }
    $bindingArgs = @{
        WorkplacePath=$activation.workplacePath; BindingsPath=$bindingsPath
        ProfilesPath=$ProfilesPath; WorkplacesPath=$WorkplacesPath
    }
    if ($InstalledPackage) { $bindingArgs.PackageRoot = $activation.packages }
    $workplace = Resolve-VoidAgentWorkplaceBinding @bindingArgs
    if ($workplace.status -cne 'workplace_bound' -or $workplace.workplaceRevision -cne $activation.workplaceRevision -or
        $workplace.platformVersion -cne $activation.platformVersion -or $workplace.profileRevision -cne $activation.profileRevision) {
        throw "The selected deployment workplace is not bound: $($workplace.status)."
    }
    $role = @(if ($workplace.PSObject.Properties['governance']) {
        $workplace.governance.authority | Where-Object role -CEQ 'workspaceDeployment'
    })
    if ($Action -eq 'status' -and !$DeploymentId) {
        $baselineFields = @('PolicyPath','PolicySha256','LocationsPath','propagation')
        $missing = @(
            if ($role.Count -ne 1) { 'workspace_deployment_policy' }
            if ($baselineFields | Where-Object { !$activation['baseline'] -or !$activation['baseline'][$_] }) {
                'baseline_configuration'
            }
        )
        return @{
            status = if ($missing.Count) { 'configuration_required' } elseif ($deploymentHeld) { 'held' } else { 'configured' }
            workspaceId = $workplace.workplaceId
            deploymentHeld = $deploymentHeld
            worktreeClosureFrozen = (Test-VoidAgentCapabilityFreeze -Capability 'worktree-closure' -RuntimeRoot $runtimeRoot)
            missing = $missing
        }
    }
    if ($role.Count -ne 1) { throw 'The bound workplace has no selected workspace deployment policy.' }
    $policyPath = $role[0].path
    $policy = Read-DeployMap $policyPath $(if ($Action -ne 'status') { 'workspace-deployment-policy' })
    $primary = @($workplace.members | Where-Object profileId -CEQ $policy.primaryProfileId)
    if ($primary.Count -ne 1) { throw "Invalid primary deployment profile '$($policy.primaryProfileId)'." }
    if (!$readOnly) {
        if ($activation['infrastructureRoot']) {
            $window = Join-Path $activation['infrastructureRoot'] '.local/maintenance-window.json'
            if ((Test-Path -LiteralPath $window) -and (Read-DeployMap $window).status -cin 'paused','failed') {
                throw 'Workspace deployment is held by the installation maintenance window.'
            }
        }
        $caller = [IO.Path]::GetFullPath((Invoke-DeployGit (Get-Location).Path @('rev-parse','--show-toplevel')))
        Assert-DeployPath $caller
        if ($caller -ne [IO.Path]::GetFullPath($primary[0].repositoryRoot)) {
            $other = @($workplace.members | Where-Object { [IO.Path]::GetFullPath($_.repositoryRoot) -eq $caller })
            if ($other.Count -ne 1) { throw 'The caller is not a bound member checkout.' }
            return @{status='no_op';reason='wrong_project';expectedProject=$policy.primaryProfileId;actualProject=$other[0].profileId}
        }
        if ($RequestedRepositoryPath) {
            $requested = [IO.Path]::GetFullPath((Invoke-DeployGit $RequestedRepositoryPath @('rev-parse','--show-toplevel')))
            if ($requested -ne $caller) { throw 'A repository override cannot redirect workspace deployment.' }
        }
        if (!$RequestPath) { throw 'Supply the reviewed workspace deployment request.' }
        $requestFile = [IO.Path]::GetFullPath($RequestPath)
        $request = Read-DeployMap $requestFile 'workspace-deployment-request'
        if ($DeploymentId -and $DeploymentId -cne $request.id) { throw 'Request ID differs from the requested deployment ID.' }
        $DeploymentId = $request.id
    }
    if (!$DeploymentId) { throw 'Supply a deployment ID.' }
    $store = Join-Path $workplace.workplacePath '.local/vaw/workspace-deployments'
    $deploymentRoot = Join-Path $store $DeploymentId
    $statePath = Join-Path $deploymentRoot 'state.json'
    Assert-DeployPath $statePath
    if ($readOnly) {
        if (!(Test-Path -LiteralPath $statePath)) { return @{status='not_started';id=$DeploymentId;primaryProject=$policy.primaryProfileId} }
        $record = Read-DeployMap $statePath
        if ($Action -eq 'status') { return $record }
        return Get-DeployClosingPlan $record $workplace $policyPath $deploymentHeld
    }
    $members = @(Get-DeployMembers $workplace $policy -ForDelivery)
    if ($activation['infrastructureRoot']) {
        foreach ($member in $workplace.members) {
            Assert-VoidAgentActivationAllowsWork -Path $member.repositoryRoot -RuntimeRoot $activation.infrastructureRoot
        }
    }
    $selected = @($request.projects | ForEach-Object profileId | Sort-Object -CaseSensitive)
    if (Compare-Object $selected @($members.id | Sort-Object -CaseSensitive) -CaseSensitive) {
        throw 'The request must select exactly one branch and commit for every member.'
    }
    $policyDirectory = Split-Path -Parent $policyPath
    $qualificationHandler = Get-DeployPinnedFile $policyDirectory $policy.qualification.path $policy.qualification.sha256
    $cutoverHandler = Get-DeployPinnedFile $policyDirectory $policy.cutover.path $policy.cutover.sha256
    $baselinePaths = @{PolicyPath=$activation.baseline.PolicyPath;LocationsPath=$activation.baseline.LocationsPath}
    $propagation = $activation.baseline.propagation
    $activationPin = @{path=$activationPath;sha256=(Get-VoidAgentFileHash -Path $activationPath)}
    $locationsPin = @{path=$baselinePaths.LocationsPath;sha256=(Get-VoidAgentFileHash -Path $baselinePaths.LocationsPath)}
    $deploymentPins = @(
        @{path=$policyPath;sha256=(Get-VoidAgentFileHash -Path $policyPath)}
        @{path=$baselinePaths.PolicyPath;sha256=$activation.baseline.PolicySha256}
        $locationsPin
        @{path=$propagation.PlanPath;sha256=$propagation.PlanSha256}
        $qualificationHandler
        $cutoverHandler
        foreach ($inputPin in @($policy['inputs'] | Where-Object { $_ })) {
            Get-DeployPinnedFile $policyDirectory $inputPin.path $inputPin.sha256
        }
    )
    $authorityFiles = @($activationPin,@{path=$workplace.definitionPath;sha256=$workplace.governance.definitionSha256}) + $deploymentPins
    Assert-DeployAuthority
    $authorityHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes(($deploymentPins.sha256 -join ':')))).ToLowerInvariant()
    $requestHash = Get-VoidAgentFileHash -Path $requestFile
    [IO.Directory]::CreateDirectory($store) | Out-Null
    $lockPath = Join-Path $store 'coordinator.lock'
    Assert-DeployPath $lockPath
    $lease = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
    try {
        if (Test-Path -LiteralPath $statePath) {
            $state = Read-DeployMap $statePath
            if ($state['sourceMode'] -cne 'reconciled-branch') {
                throw 'This legacy deployment is read-only. Reconcile its recorded effects before opening a new delivery.'
            }
            if ($state.id -cne $DeploymentId -or $state.workspaceId -cne $workplace.workplaceId -or
                $state.requestHash -cne $requestHash -or $state.authorityHash -cne $authorityHash) {
                throw 'Deployment identity or authority changed. Preserve the recorded effects.'
            }
            $expectedSelection = if ($state.activationAfter) { $state.activationAfter } else { $state.activationBefore }
            if ($state.phase -cne 'cutover_pending' -and $activationPin.sha256 -cne $expectedSelection) {
                throw 'The selected installation changed outside the approved deployment cutover.'
            }
            if ($state.status -eq 'completed') { return $state }
            if ($state.status -eq 'cancelled') { return $state }
            if ($Action -eq 'cancel') {
                if ($state.phase -cnotin 'preflight','qualification') { throw 'Deployment has delivery intent or effects and cannot be cancelled automatically.' }
                $state.status = 'cancelled'
                Save-DeployState
                return $state
            }
            if ($Action -eq 'requalify') {
                if ($state.phase -cnotin 'qualification','delivery','integration','synchronization','integrated_qualification','approval') {
                    throw 'Requalification is only available before cutover intent.'
                }
                Assert-DeployGeneration
                Update-DeployQualificationInputs
            }
        } else {
            if ($Action -ne 'run') { throw 'No deployment record exists for this request.' }
            foreach ($directory in Get-ChildItem -LiteralPath $store -Directory) {
                $otherPath = Join-Path $directory.FullName 'state.json'
                if ((Test-Path -LiteralPath $otherPath) -and (Read-DeployMap $otherPath).status -cnotin 'completed','cancelled') {
                    throw "Another deployment is still pending: '$($directory.Name)'."
                }
            }
            $current = Get-VoidAgentBaseline @baselinePaths
            if ($current.status -cne 'active') { throw 'Deployment requires an active approved baseline.' }
            Assert-DeployCoverage $current $members
            $state = @{
                contractId='void.workspace-deployment/1'; id=$DeploymentId; workspaceId=$workplace.workplaceId
                sourceMode='reconciled-branch'
                primaryProject=$policy.primaryProfileId; requestHash=$requestHash; authorityHash=$authorityHash
                activationBefore=$activationPin.sha256; activationAfter=$null
                policySha256=(Get-VoidAgentFileHash -Path $policyPath); expectedGeneration=$current.generation
                previousSnapshot=$current.snapshotId; status='incomplete'; phase='preflight'; projects=$null
                candidate=$null; integrated=$null; cutover=$null; propagation=$null; pending=$null; failure=$null
            }
            Save-DeployState
        }
        try {
            $state.failure = $null
            if ($state.phase -eq 'preflight') {
                Assert-DeployGeneration
                $state.projects = Get-DeploySources
                $state.phase = 'qualification'
                Save-DeployState
            }
            if ($state.phase -eq 'qualification') {
                Assert-DeployRefs
                Assert-DeployGeneration
                $state.candidate = Invoke-DeployQualification candidate
                Assert-DeployRefs
                Assert-DeployGeneration
                $state.phase = 'delivery'
                Save-DeployState
            }
            if ($state.phase -in 'delivery','integration' -and !(Invoke-DeployDelivery)) { return $state }
            if ($state.phase -eq 'synchronization') {
                Assert-DeployGeneration
                foreach ($member in $members) {
                    $item = $state.projects[$member.id]
                    $item.synchronized = Sync-DeployBase $member $item
                    Save-DeployState
                }
                $state.phase = 'integrated_qualification'
                Save-DeployState
            }
            if ($state.phase -eq 'integrated_qualification') {
                Assert-DeployRefs
                Assert-DeployGeneration
                $state.integrated = Invoke-DeployQualification integrated
                Assert-DeployRefs
                $state.phase = 'approval'
                Save-DeployState
            }
            if ($state.phase -in 'approval','cutover_pending') {
                Assert-DeployAuthority
                Assert-DeployRefs
                Assert-DeployGeneration
                Assert-DeployCoverage (Get-VoidAgentBaseline @baselinePaths) $members
                Assert-DeployFiles $state.integrated.evidence
                Test-VoidAgentBaselineSnapshot @baselinePaths -SnapshotId $state.integrated.snapshotId -RequireApproval | Out-Null
                $mode = if ($state.phase -eq 'cutover_pending') { 'probe' } else { 'cutover' }
                $state.phase = 'cutover_pending'
                Save-DeployState
                $cutover = Invoke-DeployCutover $mode
                if ($cutover.status -ceq 'not_applied') {
                    if ((Get-VoidAgentFileHash -Path $activationPath) -cne $state.activationBefore) {
                        throw 'The active installation changed. Cutover effects require reconciliation.'
                    }
                    $state.phase = 'approval'
                    Save-DeployState
                    return $state
                }
                $state.activationAfter = Confirm-DeployCutoverSelection $cutover
                $activationPin.sha256 = $state.activationAfter
                $state.cutover = $cutover
                $state.phase = 'propagation'
                Save-DeployState
            }
            if ($state.phase -eq 'propagation') {
                Assert-DeployAuthority
                Assert-DeployFiles (@($state.cutover.receipt,$state.cutover.evidence) + $state.integrated.evidence)
                # The native coordinator journals activation intent and reconciles the same snapshot after interruption.
                $propagationArgs = @{
                    PlanPath=$propagation.PlanPath; PlanSha256=$propagation.PlanSha256; ExpectedGeneration=$state.expectedGeneration
                    SnapshotId=$state.integrated.snapshotId; Reason="Workspace deployment $DeploymentId"
                }
                $state.propagation = Invoke-VoidAgentBaselinePropagation @baselinePaths @propagationArgs
                Save-DeployState
                if ($state.propagation.status -ne 'completed') { return $state }
                $current = Get-VoidAgentBaseline @baselinePaths
                Assert-DeployCoverage $current $members
                if ($current.snapshotId -cne $state.integrated.snapshotId -or $current.generation -ne ($state.expectedGeneration + 1) -or
                    $current.propagation -cne 'fully-adopted' -or @($current.workspaces | Where-Object { $_.purpose -ceq 'current' -and $_.status -cne 'current' }).Count) {
                    throw 'The activated baseline does not have complete current adoption.'
                }
                $state.status = 'completed'
                $state.phase = 'completed'
                Save-DeployState
            }
        } catch {
            $state.failure = $_.Exception.Message
            Save-DeployState
        }
        return $state
    } finally { $lease.Dispose() }
}

Export-ModuleMember -Function Invoke-VoidAgentWorkspaceDeployment
