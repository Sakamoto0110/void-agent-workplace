# The desktop host sends a single JSON request on stdin. VAW still owns validation and writes.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RuntimeRoot)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
# VawClient exchanges UTF-8 JSON through pipes. A hidden Windows process can
# otherwise inherit an OEM code page even when the desktop uses UTF-8.
if ([Console]::IsInputRedirected) { [Console]::InputEncoding = [Text.UTF8Encoding]::new($false) }
if ([Console]::IsOutputRedirected) { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) }
. (Join-Path $PSScriptRoot 'setup-catalog.ps1')
. (Join-Path $PSScriptRoot 'setup-review.ps1')
. (Join-Path $PSScriptRoot 'setup-profile.ps1')
. (Join-Path $PSScriptRoot 'setup-deployment.ps1')
. (Join-Path $PSScriptRoot 'setup-update.ps1')
$script:draftRoot = $null
$script:profileEdit = $null

function Invoke-Vaw([string]$File, [hashtable]$Named, [string[]]$Words = @()) {
    $output = & (Join-Path $runtime $File) @Words @Named 3>$null 4>$null 5>$null 6>$null
    ($output -join "`n") | ConvertFrom-Json -AsHashtable -Depth 50
}

function Get-Folder([string]$Value) {
    if (![IO.Path]::IsPathFullyQualified($Value)) { throw 'Choose an absolute folder path.' }
    $folder = Get-Item -LiteralPath $Value -Force
    if (!$folder.PSIsContainer) { throw "Choose a folder: '$Value'." }
    return $folder.FullName
}

function Read-Git([string]$Root, [string[]]$Arguments) {
    & git --no-optional-locks --no-lazy-fetch -C $Root @Arguments 2>$null
    if ($LASTEXITCODE) { throw "Git could not run '$($Arguments[0])' at '$Root'." }
}

function Get-RepositoryRoot([string]$Folder) {
    if (!(Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'Git is required. Install Git for Windows or put an existing Git on PATH, then retry.'
    }
    $result = @(& git --no-optional-locks -C $Folder rev-parse --show-toplevel 2>&1)
    if (!$LASTEXITCODE) { return [IO.Path]::GetFullPath([string]$result[0]) }
    if (($result -join ' ') -match 'not a git repository') { return '' }
    throw ($result -join "`n")
}

function Get-ProjectOptions {
    $options = @{RepositoryPath = Get-Folder $request.path}
    $projectFields = @{
        profileId='ProfileId'; profileRevision='ProfileRevision'; profilesPath='ProfilesPath'
        bindingsPath='BindingsPath'; remoteName='RemoteName'
    }
    foreach ($field in $projectFields.GetEnumerator()) {
        $value = $request[$field.Key]
        if (!$value) { $value = $request[$field.Value] }
        if ($value) { $options[$field.Value] = [string]$value }
    }
    if ($request.local) { $options.Local = $true }
    if (!$options.ProfileId -and !$options.ProfilesPath -and (Get-Command Get-VoidAgentProjectIdentity -ErrorAction SilentlyContinue)) {
        $identity = Get-VoidAgentProjectIdentity -RepositoryRoot $options.RepositoryPath -InfrastructureRoot $runtime
        if ($identity) {
            $registered = Get-VoidAgentProjectActivation -RepositoryRoot $options.RepositoryPath
            if (!$registered -or $registered.id -cne $identity.id) { throw 'The project identity does not match its registration.' }
            $receipt = Read-SetupProjectReceipt $options.RepositoryPath
            if (!$registered.profileBinding -and !$receipt) {
                $parent = Join-Path (Get-VawProjectState (Split-Path -Parent $options.RepositoryPath)) 'activation.json'
                if (!(Test-Path -LiteralPath $parent) -or !(Read-SetupCatalogJson $parent).packages) {
                    $options.ProfileId = $identity.profileId
                }
            }
        }
    }
    return $options
}

function Set-SetupProfileDefault([hashtable]$Options) {
    $planner = Get-Command Get-VoidAgentProjectActivationPlan
    if (!$Options.ProfileId -and !$Options.ProfilesPath -and $planner.Parameters.ContainsKey('DefaultLocalProfile') -and
        (Test-Path -LiteralPath (Join-Path $runtime 'profiles/managed-project/profile.json') -PathType Leaf)) {
        $Options.DefaultLocalProfile = 'managed-project'
    }
}

function Get-ProjectPlan([hashtable]$Options, [switch]$Selection, [switch]$Foundation) {
    Import-Module (Join-Path $runtime 'src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1')
    Import-Module (Join-Path $runtime 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
    Set-SetupProfileDefault $Options
    if ($Selection) {
        $base = Get-VoidAgentProjectActivationPlan @Options -Capability @(Get-VoidAgentRequiredProjectCapabilities)
        if ($request.excludedSkills) { $Options.ExcludedSkill = @($request.excludedSkills) }
        $Options.Capability = @(Get-VoidAgentRequiredProjectCapabilities) + @($request.capabilities | Where-Object { $_ })
    } elseif ($Foundation) {
        $Options.Capability = @(Get-VoidAgentRequiredProjectCapabilities)
    }
    $plan = if ($Selection) { Get-SetupSelectionPlan $base $Options $Options.Capability }
        else { Get-VoidAgentProjectActivationPlan @Options }
    $Options.Remove('DefaultLocalProfile')
    $Options.ProfileId = $plan.profileId
    if ($plan.bindingKind -ceq 'local') { $Options.Local = $true }
    if ($plan.capabilityIds -contains 'worktree-closure') { throw 'This plan selects the permanently retired worktree-closure capability.' }
    if (!$Foundation -and !$Selection) {
        Assert-SetupCapabilitiesSelectable $plan.capabilityIds
        Add-SetupAdapterCatalogs $plan
    }
    return $plan
}

function Get-SetupReviewToken($Plan) {
    $review = [ordered]@{
        root=$Plan.repositoryRoot; binding=$Plan.bindingKind; remote=$Plan.remoteIdentity; registry=$Plan.bindingsPath
        profile=$Plan.definitionPath; revision=$Plan.profileRevision; fingerprint=$Plan.definitionHash
        additions=@($Plan.profileAdditions); activationId=[string]$request.activationId
        selected=@($Plan.capabilityIds | Sort-Object -Unique); omissions=@($Plan.excludedSkills | Sort-Object)
        adapters=@(foreach ($row in $Plan.adapterCatalogs | Where-Object { $_.id -cin $request.agents }) {
            $manifest = Join-Path $row.destination 'void-package.json'
            [ordered]@{agent=$row.id; path=$row.destination; action=$row.action
                existing=$(if (Test-Path -LiteralPath $manifest -PathType Leaf) { (Get-FileHash -LiteralPath $manifest).Hash })
                skills=@($row.catalog.skills | ForEach-Object name | Sort-Object)
                capabilities=@($row.catalog.capabilityIds | Sort-Object)}
        })
    }
    $json = $review | ConvertTo-Json -Depth 8 -Compress
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json)))
}

function Add-SetupAdapterCatalogs([hashtable]$Plan) {
    $resolveTarget = Get-Command Get-VoidAgentProjectAdapterTarget -ErrorAction SilentlyContinue
    $rules = @(if (Get-Command Get-VoidAgentOwnerPolicy -ErrorAction SilentlyContinue) {
        (Get-VoidAgentOwnerPolicy -RuntimeRoot $runtime -Path $plan.repositoryRoot).effective
    })
    $plan.adapterCatalogs = @(foreach ($adapter in $plan.adapters) {
        $catalog = try {
            $arguments = @{ProfilePath=$plan.profilePath; Agent=$adapter.id; IncludeSelection=$true; InfrastructureRoot=$runtime
                CapabilityId=($adapter.capabilityIds ?? $plan.capabilityIds)}
            if ($adapter.excludedProjectSkills) { $arguments.ExcludeProjectSkill = $adapter.excludedProjectSkills }
            Get-VoidAgentSkills @arguments
        } catch {
            @{ complete=$false; skills=@(); diagnostics=@(@{ message=$_.Exception.Message }) }
        }
        $override = if ($request.destinations) { [string]$request.destinations[$adapter.id] }
        if ($override -and ![IO.Path]::IsPathFullyQualified($override)) { throw 'Adapter destinations must be absolute paths.' }
        $target = if ($resolveTarget) {
            Get-VoidAgentProjectAdapterTarget -Plan $plan -Agent $adapter.id -Destination $override -ReplaceAdapters:([bool]$request.replace)
        } else {
            $receipt = Read-SetupProjectReceipt $plan.repositoryRoot
            $saved = if ($receipt.profileId -ceq $plan.profileId -and $receipt.adapters) { $receipt.adapters[$adapter.id].destinationRoot }
            $destination = $override ? $override : ($saved ? $saved : (Join-Path (Get-VawProjectState $plan.repositoryRoot) "packages/$($adapter.id)"))
            $action = if (Test-Path -LiteralPath (Join-Path $destination 'void-package.json') -PathType Leaf) {
                if ($request.replace) { 'replace' } else { 'reuse' }
            } else { 'install' }
            @{destination=$destination; action=$action}
        }
        if ("block$($adapter.id)" -in $rules -or ($target.action -eq 'replace' -and 'protectPackages' -cin $rules)) {
            $target.action = 'blocked'
            $target.reason = 'Installation or replacement is blocked by project or workspace policy.'
        }
        @{id=$adapter.id; available=($adapter.available -and $catalog.complete); reason=$adapter.reason; destination=$target.destination;
            action=$target.action; destinationReason=$target.reason; catalog=$catalog}
    })
    $plan.reviewToken = Get-SetupReviewToken $plan
}

function Get-SetupProjectDiscovery([hashtable]$Options) {
    Import-Module (Join-Path $runtime 'src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1')
    Import-Module (Join-Path $runtime 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
    Set-SetupProfileDefault $Options
    $required = @(Get-VoidAgentRequiredProjectCapabilities)
    $foundation = Get-VoidAgentProjectActivationPlan @Options -Capability $required
    $catalog = Get-SetupCatalog $foundation
    $foundationAdapters = @($foundation.adapters | Where-Object { $_.available -and "block$($_.id)" -notin $catalog.policy } | ForEach-Object id)

    $receipt = Read-SetupProjectReceipt $foundation.repositoryRoot
    $installedAgents = @(if ($receipt.profileId -ceq $foundation.profileId) { $receipt.adapters.Keys })
    $disabled = @(if ($request.Contains('savedCapabilityVersions')) {
        $catalog.capabilities | Where-Object {
            "$($_.id)/$($_.version)" -cnotin @($request.savedCapabilityVersions)
        } | ForEach-Object id
    } elseif ($request.draftRoot -eq $foundation.repositoryRoot -and $request.draftProfile -ceq $foundation.profileId) {
        $request.disabledCapabilities | Where-Object { $_ }
    } elseif ($receipt.profileId -ceq $foundation.profileId) {
        $enabled = @($receipt.capabilities | Where-Object selected | ForEach-Object id)
        $catalog.capabilities | Where-Object { $_.state -eq 'available' -and $_.id -cnotin $enabled } | ForEach-Object id
    })

    $omitted = @(if (!$request.Contains('savedCapabilityVersions') -and $request.draftRoot -eq $foundation.repositoryRoot -and
        $request.draftProfile -ceq $foundation.profileId) {
        $request.excludedSkills | Where-Object { $_ }
    } elseif ($receipt.profileId -ceq $foundation.profileId) {
        $receipt.excludedSkills | Where-Object { $_ }
    })
    if ($omitted.Count) { $Options.ExcludedSkill = $omitted }
    $eligible = @($catalog.capabilities | Where-Object state -CEQ 'available' | ForEach-Object id)
    $selected = @($eligible | Where-Object { $_ -cin $required -or $_ -cnotin $disabled } | Sort-Object)
    if ('baseline-management' -cnotin $selected) {
        $selected = @($selected | Where-Object { $_ -cne 'baseline-propagation' })
    }

    if (@($required | Where-Object { $_ -cnotin $eligible }).Count) {
        return @{
            status='selection_blocked'; repositoryRoot=$foundation.repositoryRoot; profileId=$foundation.profileId
            profileRevision=$foundation.profileRevision; bindingKind=$foundation.bindingKind; referenceCatalog=$catalog
            disabledCapabilities=$disabled; installedAgents=$installedAgents; foundationAdapters=$foundationAdapters
        }
    }

    Assert-SetupCapabilitiesSelectable $selected
    $Options.ProfileRevision = $foundation.profileRevision
    $plan = Get-SetupSelectionPlan $foundation $Options $selected
    $plan.referenceCatalog = $catalog
    $plan.disabledCapabilities = $disabled
    $plan.installedAgents = $installedAgents
    $plan.foundationAdapters = $foundationAdapters
    return $plan
}

function Resolve-Installation {
    if ([string]$request.id -cnotmatch '^[a-z0-9][a-z0-9._-]{0,79}$') { throw 'Select a valid installation ID.' }
    if ($request.operation -ceq 'deployment-view' -and $request.path -and
        (Get-Command Get-VoidAgentDeploymentBinding -ErrorAction SilentlyContinue)) {
        $path=Get-Folder $request.path
        $catalog=@(Get-VoidAgentScopeCatalog -InfrastructureRoot $runtime -Path $path)
        $match=@($catalog | Where-Object { $_.id -ceq $request.id -and $_.root -ieq $path })
        if ($match.Count -ne 1 -or $match[0].status -cne 'resolved' -or $match[0].ownerId) {
            throw 'Refresh the deployment owner before continuing.'
        }
        $match[0].deploymentBinding=Get-VoidAgentDeploymentBinding -InfrastructureRoot $runtime -Path $path -Catalog $catalog
        return $match[0]
    }
    if ((Get-Command Resolve-VoidAgentScope -ErrorAction SilentlyContinue) -and
        ($request.operation -in 'review-configuration','update','policy','inventory','artifacts','deployment-view' -or $request.verb -eq 'check')) {
        return Resolve-VoidAgentScope -InfrastructureRoot $runtime -Id $request.id -Path $request.path
    }
    $target = Get-VoidAgentLocalActivation -InfrastructureRoot $runtime -Id $request.id
    if ($target.status -notin 'resolved','deleted','deleting') { throw "Installation '$($request.id)' is $($target.status)." }
    if ($request.path -and !([IO.Path]::GetFullPath([string]$request.path)).Equals($target.root, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The installation root has changed. Refresh the list before trying again.'
    }
    return $target
}

function Get-WorkspaceMemberPlan {
    $root = Get-Folder $request.path
    $definitionRoot = Join-Path $root '.governance/workplaces'
    if (Get-ChildItem -LiteralPath $definitionRoot -Directory -ErrorAction SilentlyContinue | Where-Object {
        Test-Path -LiteralPath (Join-Path $_.FullName 'workplace.json') -PathType Leaf
    } | Select-Object -First 1) {
        throw 'This workspace uses governed profiles. Use its declared installation procedure and deployment policy.'
    }
    $layout = Invoke-Vaw 'Activate.ps1' @{Type='Workspace'; Root=$root; ResolveOnly=$true}
    if ($layout.status -ne 'resolved') { throw $layout.message }
    $members = @($request.members | ForEach-Object { Get-Folder $_ } | Sort-Object -Unique)
    if (!$members.Count -or @($members | Where-Object { $_ -notin @($layout.members | ForEach-Object root) }).Count) {
        throw 'Select at least one direct Git member of this workspace.'
    }
    $agents = @($request.agents | Where-Object { $_ -cin 'codex','claude' } | Sort-Object -Unique)
    if (!$agents.Count -or $agents.Count -ne @($request.agents).Count) { throw 'Select at least one valid adapter.' }
    $plans = @(foreach ($member in $members) {
        $plan = Get-SetupProjectDiscovery @{RepositoryPath=$member}
        if ($plan.status -ne 'planned') { throw "Member '$member' cannot be configured in its current state." }
        $chosen = @($plan.adapterCatalogs | Where-Object { $_.id -cin $agents })
        $existing = @(foreach ($entry in (Get-VoidAgentLocalActivation -InfrastructureRoot $runtime).activations) {
            if ($entry.type -eq 'project' -and $entry.activationPath -eq (Join-Path (Get-VawProjectState $member) 'activation.json')) { $entry.id }
        })
        [ordered]@{ root=$member; profile=$plan.profileId; revision=$plan.profileRevision; existingId=($existing -join '');
            capabilities=@($plan.capabilityIds); local=($plan.bindingKind -ceq 'local'); excludedSkills=@($plan.excludedSkills | Where-Object { $_ }); destinations=@($chosen | ForEach-Object destination);
            available=(@($chosen | Where-Object { !$_.available -or $_.action -eq 'blocked' }).Count -eq 0 -and
                !@($plan.installedAgents | Where-Object { $_ -cnotin $agents }).Count); reviewToken=$plan.reviewToken;
            skills=@($chosen | ForEach-Object { "$($_.id): " + ($_.catalog.skills.name -join ', ') }) }
    })
    $preview = [ordered]@{ status='planned'; root=$root; members=$plans; agents=$agents; activationId=[string]$request.activationId }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($preview | ConvertTo-Json -Depth 10 -Compress))
    $preview.token = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    return $preview
}

function Get-setupInventory([string]$Root) {
    $worktrees = @(Read-Git $Root @('worktree','list','--porcelain'))
    $branches = @(Read-Git $Root @('for-each-ref','--format=%(refname:short)%09%(objectname:short)%09%(worktreepath)','refs/heads','refs/remotes'))
    $releases = @()
    $gitCommon = @(Read-Git $Root @('rev-parse','--path-format=absolute','--git-common-dir'))[0]
    $gitDir = @(Read-Git $Root @('rev-parse','--absolute-git-dir'))[0]
    $releaseRoot = Join-Path $gitCommon 'vaw-worktree-release'
    if ($gitCommon -eq $gitDir -and (Test-Path -LiteralPath $releaseRoot -PathType Container)) {
        $releases = @(Get-ChildItem -LiteralPath $releaseRoot -File -Filter '*.json' | Where-Object BaseName -CNE 'authority' | ForEach-Object {
            $report = Invoke-Vaw 'vaw.ps1' @{Id=$_.BaseName; RepositoryPath=$Root} @('worktree-release','status')
            $report
        })
    }
    return @{root=$Root; worktrees=$worktrees; branches=$branches; releases=$releases}
}

try {
    $request = [Console]::In.ReadToEnd() | ConvertFrom-Json -AsHashtable -Depth 32
    $runtime = Get-Folder $RuntimeRoot
    $reader = $runtime
    $legacy = !(Test-Path -LiteralPath (Join-Path $runtime 'src/VoidAgent.Activation/Resolution.ps1'))
    if ($legacy) {
        # A portable 0.17 UI may inspect a selected 0.16 runtime. Do not write
        # new-format policy into an older registry or activate its packages.
        $reader = @((Join-Path $PSScriptRoot '../runtime'), (Join-Path $PSScriptRoot '../../..')) |
            Where-Object { Test-Path -LiteralPath (Join-Path $_ 'src/VoidAgent.Activation/Resolution.ps1') } |
            Select-Object -First 1
        if (!$reader) { throw 'Open a complete 0.17 installation to inspect this legacy runtime.' }
        $reader = [IO.Path]::GetFullPath($reader)
        if ($request.apply -or $request.operation -in 'activate-project','activate-workspace','workspace-members-apply','initialize-git' -or
            ($request.operation -eq 'lifecycle' -and $request.verb -ne 'check')) {
            throw 'This older runtime supports inspection only. Select a qualified 0.17 installation to make changes.'
        }
    }
    . (Join-Path $reader 'src/VoidAgent.Filesystem/Storage.ps1')
    Import-Module (Join-Path $reader 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    $mode = Get-VawGenerationContext $runtime
    $inspectionOnly = $legacy -or $mode.inspectionOnly
    if ($mode.inspectionOnly -and ($request.apply -or
        $request.operation -cnotin 'list','catalog','catalog-detail','review-configuration','inventory','artifacts','policy','lifecycle','deployment-view' -or
        ($request.operation -ceq 'lifecycle' -and $request.verb -cne 'check'))) {
        throw 'The selected generation is available for inspection only.'
    }
    # Resolving a workspace reloads the filesystem module in the workplace
    # module's own scope. Import the policy reader here only after resolution.
    if ($request.operation -ceq 'deployment-view') { $deploymentTarget = Resolve-Installation }
    $deploymentRuntime = $null
    if (!$legacy -and $request.operation -cin 'deployment-view','deployment-action') {
        $filesystem = Join-Path $runtime 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1'
        if (Test-Path -LiteralPath $filesystem -PathType Leaf) {
            Import-Module $filesystem -DisableNameChecking
            $deploymentRuntime = $runtime
        }
    }
    $result = switch -CaseSensitive ($request.operation) {
        'update' {
            if ($inspectionOnly) { throw 'The selected runtime is available for inspection only.' }
            Invoke-SetupUpdate
        }
        'deployment-view' {
            Invoke-SetupDeployment -Request $request -Target $deploymentTarget -InspectionOnly $inspectionOnly -RuntimeRoot $deploymentRuntime
        }
        'deployment-action' { throw (Get-SetupDeploymentAccess $deploymentRuntime).reason }
        'list' {
            $version = (Get-Content -LiteralPath (Join-Path $runtime 'version.json') -Raw | ConvertFrom-Json).version
            $filter = @{InfrastructureRoot=$runtime}
            if ($request.path) { $filter.Path = Get-Folder $request.path }
            $items = @(Get-VoidAgentScopeCatalog @filter)
            $entries = @(foreach ($entry in $items) {
                try {
                    $record = $entry
                    $record.platformVersion = $version
                    if ($record.status -eq 'resolved') {
                        if ($legacy) { $record.reasons += 'Inspection only. The selected runtime predates 0.17.' }
                        $selection = if ($record.selectionPath) { Read-SetupCatalogJson $record.selectionPath }
                        $record.platformVersion = if ($selection.platformVersion) { $selection.platformVersion } else { $version }
                        if ($record.installedSelection) { $record.setup = 'selected_packages' }
                        $receipt = if ($record.type -ceq 'project') { Read-SetupProjectReceipt $record.root }
                        if ($receipt) {
                            $record.platformVersion = if ($receipt.platformVersion) { $receipt.platformVersion }
                                else { Get-SetupPackageVersion @(Get-SetupReceiptPackages $receipt) }
                            $record.setup = $receipt.status
                            $record.adapters = @($receipt.adapters.Keys)
                            $record.profileId = $receipt.profileId
                        }
                    }
                    $record
                } catch {
                    $entry.status = 'error'
                    $entry.message = $_.Exception.Message
                    $entry
                }
            })
            $sorted = @(foreach ($top in $entries | Where-Object { !$_.ownerId } | Sort-Object id) {
                $children = @($entries | Where-Object ownerId -CEQ $top.id | Sort-Object id)
                $top.childCount = $children.Count
                $top
                $children
            })
            @{status='listed'; version=$version; activations=$sorted; inspectionOnly=$inspectionOnly; selectedVersion=$mode.selectedVersion}
        }
        'policy' {
            $target = Resolve-Installation
            if ($target.status -ne 'resolved') { throw 'Choose a registered installation.' }
            if (!(Get-Command Get-VoidAgentOwnerPolicy -ErrorAction SilentlyContinue)) {
                throw 'This runtime does not support owner policies. Choose the updated VAW runtime.'
            }
            $policy = if ($request.apply -eq $true) {
                if ($request.rules -isnot [array]) { throw 'Provide a complete rule list.' }
                Set-VoidAgentOwnerPolicy -RuntimeRoot $runtime -Path $target.root -Id $target.id -ExpectedToken $request.token -Rules $request.rules
            } else { Get-VoidAgentOwnerPolicy -RuntimeRoot $runtime -Path $target.root }
            $registry = Read-SetupCatalogJson (Join-Path $runtime 'capabilities/registry.json')
            if ($target.type -eq 'project' -and $target.selectionPath) {
                $selection = Read-SetupCatalogJson $target.selectionPath
                $packages = if ($target.setup -eq 'workspace') {
                    foreach ($path in $selection.packages) { Read-SetupReviewPackage $path }
                } else { Get-SetupReceiptPackages (Read-SetupProjectReceipt $target.root) }
                $policy.skillOptions = @(foreach ($package in $packages) {
                    if (!$package.manifest -or $package.manifest.profileId -cne $target.profileId) { continue }
                    foreach ($name in $package.manifest.skills) {
                        if ($name -cne 'project-binding') { "hide/$($package.manifest.agentId)/$name" }
                    }
                })
            }
            $policy.inspectionOnly = $inspectionOnly
            $policy.options = @($registry.capabilities | Where-Object id -CNotIn @('project-binding','skill-discovery','workspace-deployment','deployment','worktree-closure') |
                ForEach-Object id | Sort-Object -Unique)
            $policy
        }
        'review-configuration' { Get-SetupConfigurationReview (Resolve-Installation) }
        'probe' {
            $folder = Get-Folder $request.path
            if ($request.type -eq 'Workspace') {
                $layout = Invoke-Vaw 'Activate.ps1' @{Type='Workspace'; Root=$folder; ResolveOnly=$true}
                if ($layout.status -ne 'resolved') { $layout; break }
                $memberRoots = @($layout.members | ForEach-Object root)
                $gitWorkspace = Test-Path -LiteralPath (Join-Path $folder '.git')
                $layout.folders = @(Get-ChildItem -LiteralPath $folder -Directory | Where-Object {
                    !$gitWorkspace -and !$_.Name.StartsWith('.') -and $_.FullName -notin $memberRoots -and
                        ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0
                } | ForEach-Object FullName)
                $layout.definitions = @(Get-ChildItem -LiteralPath (Join-Path $folder '.governance/workplaces') -Directory -ErrorAction SilentlyContinue |
                    ForEach-Object {
                        $definitionPath = Join-Path $_.FullName 'workplace.json'
                        if (Test-Path -LiteralPath $definitionPath -PathType Leaf) {
                            $definition = Get-Content -LiteralPath $definitionPath -Raw | ConvertFrom-Json -AsHashtable
                            @{id=$definition.id; revision=$definition.revision; profileRevision=$definition.profileRevision;
                                platformVersion=$definition.platformVersion; members=@(foreach ($member in $definition.members) {
                                    $profilePath = Join-Path (Join-Path $folder '.governance/profiles') "$($member.profileId)/profile.json"
                                    if ($member.profileId -cnotmatch '^[a-z0-9][a-z0-9-]*$' -or !(Test-Path -LiteralPath $profilePath -PathType Leaf)) {
                                        @{id=$member.profileId; status='missing_profile'}
                                        continue
                                    }
                                    Import-Module (Join-Path $runtime 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
                                    $memberCatalogs = @(foreach ($agent in 'codex','claude') {
                                        try { Get-VoidAgentSkills -ProfilePath $profilePath -Agent $agent -IncludeSelection -InfrastructureRoot $runtime }
                                        catch { @{agent=$agent; complete=$false; message=$_.Exception.Message} }
                                    })
                                    @{id=$member.profileId; catalogs=$memberCatalogs}
                                })}
                        }
                    })
                $layout
            } else {
                $repo = Get-RepositoryRoot $folder
                if ($repo -and (Get-Command Test-VawWorkspaceDeclaration -ErrorAction SilentlyContinue) -and
                    (Test-VawWorkspaceDeclaration $repo)) {
                    throw "Select Workspace and discover '$repo'. Its Git repository describes the workspace."
                }
                @{status=$(if ($repo) { 'repository' } else { 'git_required' }); root=$folder; repositoryRoot=$repo}
            }
        }
        'initialize-git' {
            $folder = Get-Folder $request.path
            if ($request.confirmed -ne $true) { throw 'Confirm creation of the local Git repository.' }
            $repo = Get-RepositoryRoot $folder
            if ($repo -and $repo -ne $folder) { throw "The folder already belongs to '$repo'." }
            if (!$repo) { Read-Git $folder @('init','--quiet') | Out-Null }
            @{status='initialized'; repositoryRoot=(Get-RepositoryRoot $folder)}
        }
        'catalog' { Get-SetupCatalog }
        'discover' {
            try { $plan = Get-SetupProjectDiscovery (Get-ProjectOptions) }
            catch {
                $selection = $_.Exception.Data['vaw.profileSelection']
                if (!$selection -and $_.Exception.Message -cmatch "^Select an approved profile for remote '([^']+)' with -ProfileId\.$") {
                    $selection = @{status='profile_required'; remoteName=$Matches[1]}
                }
                if (!$selection) { throw }
                $selection
                break
            }
            $plan
        }
        'preview' { Get-ProjectPlan (Get-ProjectOptions) -Selection }
        'skill' {
            $plan = Get-ProjectPlan (Get-ProjectOptions) -Selection:([bool]$request.useSelection)
            Get-VoidAgentSkills -ProfilePath $plan.profilePath -Agent $request.agent -Name $request.name -IncludeSelection `
                -InfrastructureRoot $runtime -CapabilityId $plan.capabilityIds
        }
        'catalog-detail' {
            $plan = if ($request.path) { Get-ProjectPlan (Get-ProjectOptions) -Foundation }
            $entry = (Get-SetupCatalog $plan).skills | Where-Object key -CEQ $request.key | Select-Object -First 1
            if (!$entry -or $entry.state -ne 'available' -or !$entry.path) { throw 'Select an available skill to read its instructions.' }
            @{status='skill'; content=[IO.File]::ReadAllText($entry.path); readContracts=$entry.readContracts; writeContracts=$entry.writeContracts}
        }
        'activate-project' {
            $options = Get-ProjectOptions
            $plan = Get-ProjectPlan $options -Selection
            if ($request.reviewToken -and $plan.reviewToken -cne $request.reviewToken) {
                throw 'The installation, binding or package selection changed. Review the plan again.'
            }
            if ($plan.profileRevision -cne $request.expectedRevision -or $plan.profileId -cne $request.expectedProfile) {
                throw 'The project profile changed. Review the plan again.'
            }
            $agents = @($request.agents | Where-Object { $_ -cin 'codex','claude' } | Sort-Object -Unique)
            if (!$agents.Count -or $agents.Count -ne @($request.agents).Count) { throw 'Select at least one valid adapter.' }
            if (@($plan.adapterCatalogs | Where-Object { $_.id -cin $agents -and !$_.available }).Count) { throw 'A selected adapter has an incomplete catalog.' }
            $root = $options.RepositoryPath
            if (Get-Command Assert-VoidAgentPackagePolicy -ErrorAction SilentlyContinue) {
                Assert-VoidAgentPackagePolicy -RuntimeRoot $runtime -Path $root -Agents $agents -Capabilities $plan.capabilityIds -Replace:([bool]$request.replace)
            }
            $state = Get-VoidAgentActivationRestrictions -RuntimeRoot $runtime -Path $root
            if ($state.paused -or !$state.skillsEnabled) { throw 'Resume work and enable skill discovery before installation.' }
            $current = Read-SetupProjectReceipt $root
            if ($current.status -eq 'completed' -and @($current.adapters.Keys | Where-Object { $_ -cnotin $agents }).Count) {
                throw 'Keep installed adapters selected to preserve their receipts. Choose their skills individually.'
            }
            if ($root -ne $plan.repositoryRoot) { throw 'Use the detected Git root for activation.' }
            $options.Remove('RepositoryPath')
            $options.Type = 'Project'
            $options.Root = $root
            $options.Adapter = $agents
            $options.ProfileRevision = $plan.profileRevision
            if ($request.replace) { $options.ReplaceAdapters = $true }
            if ($request.activationId) { $options.ActivationId = [string]$request.activationId }
            foreach ($agent in $agents) {
                $target = $plan.adapterCatalogs | Where-Object id -CEQ $agent
                if ($request.expectedSkills -and (!$request.expectedSkills[$agent] -or
                    (Compare-Object @($request.expectedSkills[$agent]) @($target.catalog.skills.name) -CaseSensitive))) {
                    throw "The '$agent' skill selection changed. Review the plan again."
                }
                if ($target.action -ceq 'blocked') { throw $target.destinationReason }
                if ($request.expectedDestinations -and $request.expectedDestinations[$agent] -cne $target.destination) {
                    throw "The '$agent' destination changed. Review the plan again."
                }
                $options["${agent}Destination"] = [string]$target.destination
            }
            Invoke-SetupProfileApply $plan $options
        }
        'activate-workspace' {
            $root = Get-Folder $request.path
            $options = @{Type='Workspace'; Root=$root}
            if ($request.activationId) { $options.ActivationId = [string]$request.activationId }
            Invoke-Vaw 'Activate.ps1' $options
        }
        'workspace-members-preview' { Get-WorkspaceMemberPlan }
        'workspace-members-apply' {
            $plan = Get-WorkspaceMemberPlan
            if ($request.token -cne $plan.token) { throw 'The workspace plan changed. Review it again.' }
            if (@($plan.members | Where-Object { !$_.available }).Count) { throw 'The workspace includes an unavailable member adapter.' }
            $workspaceOptions = @{Type='Workspace'; Root=$plan.root}
            if ($plan.activationId) { $workspaceOptions.ActivationId = $plan.activationId }
            $registered = Invoke-Vaw 'Activate.ps1' $workspaceOptions
            if ($registered.status -notin 'ready','initialized') { throw $registered.message }
            $receipts = @(foreach ($member in $plan.members) {
                try {
                    $options = @{Type='Project'; Root=$member.root; Adapter=$plan.agents; ProfileId=$member.profile;
                        WorkspaceOwnerId=$registered.activation.id;
                        ProfileRevision=$member.revision; Capability=$member.capabilities}
                    if ($member.local) { $options.Local = $true }
                    if ($member.excludedSkills) { $options.ExcludedSkill = $member.excludedSkills }
                    if ($member.existingId) { $options.ActivationId = $member.existingId }
                    $receipt = Invoke-Vaw 'Activate.ps1' $options
                    @{root=$member.root; status=$receipt.status; activationId=$receipt.activation.id; receipt=$receipt}
                } catch { @{root=$member.root; status='error'; message=$_.Exception.Message} }
            })
            @{status=$(if (@($receipts | Where-Object status -NE 'completed').Count) { 'incomplete' } else { 'completed' });
                id=$registered.activation.id; members=$receipts}
        }
        'lifecycle' {
            $target = Resolve-Installation
            $verb = [string]$request.verb
            if ($verb -cin 'hide-skills','show-skills') {
                $effective = Get-VoidAgentActivationRestrictions -Path $target.root -RuntimeRoot $runtime
                if ($effective.paused) { throw 'Resume the installation and any paused parent workspace first.' }
                $action = if ($verb -ceq 'hide-skills') { 'disable' } else { 'enable' }
                Invoke-VoidAgentActivationLifecycle -InfrastructureRoot $runtime -Id $target.id -Action $action -Confirm:$false
                break
            }
            if ($verb -notin 'pause','disable','resume','check') { throw 'Unsupported lifecycle action.' }
            $options = @{ Id=$target.id }
            if ($verb -eq 'check') {
                if ($target.type -eq 'project') { $options.RepositoryPath=$target.root } else { $options.WorkspacePath=$target.root }
            }
            if ($verb -eq 'disable') { $verb = 'pause'; $options.All = $true }
            if ($legacy) {
                $options.InfrastructureRoot = $runtime
                $output = & (Join-Path $reader 'vaw.ps1') check @options
                ($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 50
            } else { Invoke-Vaw 'vaw.ps1' $options @($verb) }
        }
        'removal' {
            if ($request.apply -isnot [bool] -or $request.purge -isnot [bool] -or
                $request.path -isnot [string] -or ![IO.Path]::IsPathFullyQualified($request.path)) {
                throw 'Select the installation and review the exact removal action first.'
            }
            $target = Resolve-Installation
            $inspectionOnly = $inspectionOnly -or !(Get-Command Invoke-VoidAgentActivationLifecycle).Parameters.ContainsKey('ConfirmedRemoval')
            if ($target.type -ceq 'workspace' -and !(Get-Command Invoke-VoidAgentActivationLifecycle).Parameters.ContainsKey('ReviewedMemberIds')) {
                $inspectionOnly = $true
            }
            $options = @{InfrastructureRoot=$runtime; Id=$target.id; Action='delete'; Preview=(!$request.apply)}
            if ($request.apply) {
                if ($inspectionOnly) { throw 'This runtime supports removal previews only.' }
                if ($request.confirmed -isnot [bool] -or !$request.confirmed -or
                    $request.token -isnot [string] -or $request.token -cnotmatch '\A[A-F0-9]{64}\z') {
                    throw 'Review and confirm a current removal plan before applying.'
                }
                $options.ConfirmedRemoval = $true
                $options.ExpectedPreview = [string]$request.token
                if ($target.type -ceq 'workspace') {
                    if ($request.reviewedMemberIds -isnot [array] -or
                        @($request.reviewedMemberIds | Where-Object { $_ -isnot [string] }).Count) {
                        throw 'Review the affected projects with an updated VAW Setup.'
                    }
                    $options.ReviewedMemberIds = $request.reviewedMemberIds
                }
            }
            if ($request.purge) {
                $options.Action = 'purge'
                if ($request.apply) {
                    $options.PurgePhrase = [string]$request.phrase
                    $options.PurgePath = [string]$request.confirmedPath
                }
            }
            $removal=Invoke-VoidAgentActivationLifecycle @options
            $removal.inspectionOnly=$inspectionOnly
            $removal
        }
        'inventory' {
            $target = Resolve-Installation
            if ($target.status -ne 'resolved') { throw 'Select an active registration.' }
            $roots = if ($target.type -eq 'workspace') {
                $layout = Invoke-Vaw 'Activate.ps1' @{Type='Workspace'; Root=$target.root; ResolveOnly=$true}
                if ($layout.status -ne 'resolved') { throw $layout.message }
                @($layout.members | ForEach-Object root)
            } else { @($target.root) }
            @{status='inventory'; repositories=@(foreach ($root in $roots) { Get-setupInventory $root })}
        }
        'artifacts' {
            $target = Resolve-Installation
            if (!$request.policy) { throw 'Pick the owner settings for these artifacts.' }
            Invoke-Vaw 'scripts/build-artifacts.ps1' @{PolicyPath=[string]$request.policy} @('plan')
        }
        default { throw 'Unknown VAW Setup operation.' }
    }
    $result | ConvertTo-Json -Depth 32
} catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json -Depth 4
    exit 1
} finally {
    if ($script:draftRoot -and (Test-Path -LiteralPath $script:draftRoot)) {
        $folder = Get-Item -LiteralPath $script:draftRoot -Force
        if ($folder.Parent.FullName -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
            $folder.Name -clike 'vaw-profile-*' -and !$folder.LinkType) {
            Remove-Item -LiteralPath $folder.FullName -Recurse -Force
        }
    }
}
