# The desktop host sends a single JSON request on stdin. VAW still owns validation and writes.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RuntimeRoot)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
. (Join-Path $PSScriptRoot 'setup-catalog.ps1')
. (Join-Path $PSScriptRoot 'setup-review.ps1')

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
    return $options
}

function Get-ProjectPlan([hashtable]$Options, [switch]$Selection, [switch]$Foundation) {
    Import-Module (Join-Path $runtime 'src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1')
    Import-Module (Join-Path $runtime 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
    if ($Selection) {
        $Options.Capability = @(Get-VoidAgentRequiredProjectCapabilities) + @($request.capabilities | Where-Object { $_ })
    } elseif ($Foundation) {
        $Options.Capability = @(Get-VoidAgentRequiredProjectCapabilities)
    }
    $plan = Get-VoidAgentProjectActivationPlan @Options
    if ($plan.capabilityIds -contains 'worktree-closure') { throw 'This plan selects the permanently retired worktree-closure capability.' }
    if (!$Foundation) { Assert-SetupCapabilitiesSelectable $plan.capabilityIds }
    $resolveTarget = Get-Command Get-VoidAgentProjectAdapterTarget -ErrorAction SilentlyContinue
    $plan.adapterCatalogs = @(foreach ($adapter in $plan.adapters) {
        $catalog = try {
            Get-VoidAgentSkills -ProfilePath $plan.profilePath -Agent $adapter.id -IncludeSelection -InfrastructureRoot $runtime -CapabilityId $plan.capabilityIds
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
            $destination = $override ? $override : ($saved ? $saved : (Join-Path $plan.repositoryRoot ".governance/.local/packages/$($adapter.id)"))
            $action = if (Test-Path -LiteralPath (Join-Path $destination 'void-package.json') -PathType Leaf) {
                if ($request.replace) { 'replace' } else { 'reuse' }
            } else { 'install' }
            @{destination=$destination; action=$action}
        }
        @{id=$adapter.id; available=$adapter.available; reason=$adapter.reason; destination=$target.destination;
            action=$target.action; destinationReason=$target.reason; catalog=$catalog}
    })
    return $plan
}

function Resolve-Installation {
    if ([string]$request.id -cnotmatch '^[a-z0-9][a-z0-9._-]{0,79}$') { throw 'Select a valid installation ID.' }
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
        $plan = Get-ProjectPlan @{RepositoryPath=$member}
        $chosen = @($plan.adapterCatalogs | Where-Object { $_.id -cin $agents })
        $existing = @(foreach ($entry in (Get-VoidAgentLocalActivation -InfrastructureRoot $runtime).activations) {
            if ($entry.type -eq 'project' -and $entry.activationPath -eq (Join-Path $member '.governance/.local/activation.json')) { $entry.id }
        })
        [ordered]@{ root=$member; profile=$plan.profileId; revision=$plan.profileRevision; existingId=($existing -join '');
            capabilities=@($plan.capabilityIds); destinations=@($chosen | ForEach-Object destination);
            available=(@($chosen | Where-Object { !$_.available }).Count -eq 0);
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
    Import-Module (Join-Path $runtime 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    $result = switch -CaseSensitive ($request.operation) {
        'list' {
            $version = (Get-Content -LiteralPath (Join-Path $runtime 'version.json') -Raw | ConvertFrom-Json).version
            $index = Get-VoidAgentLocalActivation -InfrastructureRoot $runtime
            $entries = @(foreach ($entry in $index.activations) {
                try {
                    $record = Get-VoidAgentLocalActivation -InfrastructureRoot $runtime -Id $entry.id
                    $record.platformVersion = $version
                    if ($record.status -eq 'resolved') {
                        $selection = Get-Content -LiteralPath $record.activationPath -Raw | ConvertFrom-Json -AsHashtable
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
            @{status='listed'; version=$version; activations=$entries}
        }
        'review-configuration' { Get-SetupConfigurationReview (Resolve-Installation) }
        'probe' {
            $folder = Get-Folder $request.path
            if ($request.type -eq 'Workspace') {
                $layout = Invoke-Vaw 'Activate.ps1' @{Type='Workspace'; Root=$folder; ResolveOnly=$true}
                if ($layout.status -ne 'resolved') { $layout; break }
                $memberRoots = @($layout.members | ForEach-Object root)
                $layout.folders = @(Get-ChildItem -LiteralPath $folder -Directory | Where-Object {
                    !$_.Name.StartsWith('.') -and $_.FullName -notin $memberRoots -and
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
            try { $plan = Get-ProjectPlan (Get-ProjectOptions) -Foundation }
            catch {
                $selection = $_.Exception.Data['vaw.profileSelection']
                if (!$selection -and $_.Exception.Message -cmatch "^Select an approved profile for remote '([^']+)' with -ProfileId\.$") {
                    $selection = @{status='profile_required'; remoteName=$Matches[1]}
                }
                if (!$selection) { throw }
                $selection
                break
            }
            $plan.referenceCatalog = Get-SetupCatalog $plan
            $setupPath = Join-Path $plan.repositoryRoot '.governance/.local/project-setup.json'
            if (Test-Path -LiteralPath $setupPath -PathType Leaf) {
                $receipt = Read-SetupCatalogJson $setupPath
                if ($receipt.profileId -ceq $plan.profileId) {
                    $plan.previouslyDisabled = @($receipt.capabilities | Where-Object { $_.available -and !$_.selected } | ForEach-Object id)
                    $plan.installedAgents = @($receipt.adapters.Keys)
                }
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
            if ($plan.profileRevision -cne $request.expectedRevision -or $plan.profileId -cne $request.expectedProfile) {
                throw 'The project profile changed. Review the plan again.'
            }
            $agents = @($request.agents | Where-Object { $_ -cin 'codex','claude' } | Sort-Object -Unique)
            if (!$agents.Count -or $agents.Count -ne @($request.agents).Count) { throw 'Select at least one valid adapter.' }
            if (@($plan.adapterCatalogs | Where-Object { $_.id -cin $agents -and !$_.available }).Count) { throw 'A selected adapter has an incomplete catalog.' }
            $root = $options.RepositoryPath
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
                if ($target.action -ceq 'blocked') { throw $target.destinationReason }
                if ($request.expectedDestinations -and $request.expectedDestinations[$agent] -cne $target.destination) {
                    throw "The '$agent' destination changed. Review the plan again."
                }
                $options["${agent}Destination"] = [string]$target.destination
            }
            Invoke-Vaw 'Activate.ps1' $options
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
                        ProfileRevision=$member.revision; Capability=$member.capabilities}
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
            if ($verb -notin 'pause','disable','resume','check') { throw 'Unsupported lifecycle action.' }
            $options = @{ Id=$target.id }
            if ($verb -eq 'disable') { $verb = 'pause'; $options.All = $true }
            Invoke-Vaw 'vaw.ps1' $options @($verb)
        }
        'removal' {
            $target = Resolve-Installation
            $options = @{InfrastructureRoot=$runtime; Id=$target.id; Action='delete'; Preview=(!$request.apply)}
            if ($request.apply) {
                if ([string]$request.token -cnotmatch '^[A-F0-9]{64}$') { throw 'Review a current removal plan before applying.' }
                $options.ExpectedPreview = [string]$request.token
            }
            if ($request.purge) {
                $options.Action = 'purge'
                if ($request.apply) {
                    $options.PurgePhrase = [string]$request.phrase
                    $options.PurgePath = [string]$request.confirmedPath
                }
            }
            Invoke-VoidAgentActivationLifecycle @options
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
            if (!$request.policy) { throw 'Pick the existing workspace-cleanup policy for these artifacts.' }
            Invoke-Vaw 'scripts/workspace-cleanup.ps1' @{PolicyPath=[string]$request.policy} @('plan')
        }
        default { throw 'Unknown VAW Setup operation.' }
    }
    $result | ConvertTo-Json -Depth 32
} catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json -Depth 4
    exit 1
}
