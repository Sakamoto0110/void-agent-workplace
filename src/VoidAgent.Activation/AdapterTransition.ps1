# Source-runtime, same-revision adapter replacement. No registration, rebinding,
# member edits, policy migration, global maintenance or arbitrary destinations.
function Get-AdapterDigest([byte[]]$Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-AdapterBytes($Value) {
    return ,([Text.Encoding]::UTF8.GetBytes(($Value | ConvertTo-Json -Compress -Depth 96)))
}

function Write-AdapterRecord([string]$Path, [byte[]]$Bytes, [string]$Expected) {
    $path = Get-ActivationPath $Path
    $temp = Join-Path ([IO.Path]::GetDirectoryName($path)) ('.adapter-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $stream = [IO.File]::Open($temp,'CreateNew','Write','None')
    try {
        try { $stream.Write($Bytes); $stream.Flush($true) } finally { $stream.Dispose() }
        if (!$Expected) { [IO.File]::Move($temp,$path); return }
        if ((Get-VoidAgentFileHash $path) -cne $Expected) { throw "Concurrent change to '$path'." }
        [IO.File]::Replace($temp,$path,[NullString]::Value)
    } finally { [IO.File]::Delete($temp) }
}

function Add-AdapterLock($Leases,[string]$Path) {
    $path = Get-ActivationPath $Path
    try { $Leases.Add([IO.File]::Open($path,'OpenOrCreate','ReadWrite','None')) }
    catch { throw "Cannot obtain exclusive writer access to '$path'. $($_.Exception.Message)" }
}

function Get-AdapterFilePin([string]$Path,$Leases) {
    Assert-PlainGenerationPath $Path
    $file = [IO.File]::Open($Path,'Open','Read','Read')
    try {
        $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($file)).ToLowerInvariant()
        if ($null -ne $Leases) { $Leases.Add($file); $file=$null }
        return $digest
    } finally { if ($file) { $file.Dispose() } }
}

function Get-AdapterSourceHead([string]$Root) {
    $head = (Invoke-ActivationGit $Root @('rev-parse','--verify','HEAD')).output[0]
    $trees = @('adapters','capabilities','contracts','schemas','src','examples/documentation','scripts','version.json','vaw.ps1')
    if ($head -cnotmatch '^[0-9a-f]{40}$' -or
        (Invoke-ActivationGit $Root @('status','--porcelain=v1','--untracked-files=normal')).output.Count -or
        (Invoke-ActivationGit $Root (@('ls-files','--others','--ignored','--exclude-standard','--') + $trees)).output.Count) {
        throw 'Use a clean committed source runtime without ignored package inputs.'
    }
    foreach ($name in $trees) {
        $path = Join-Path $Root $name
        Assert-PlainGenerationPath $path
        if ([IO.Directory]::Exists($path) -and (Get-ChildItem -LiteralPath $path -Force -Recurse -Attributes ReparsePoint)) {
            throw "Linked runtime inputs in '$name'."
        }
    }
    return [string]$head
}

# Validate the complete file set, including unexpected files and nested links.
# Inventory keys are claims only. Enumerate the managed tree to choose files to open.
function Test-AdapterInventory($Target, $Selection, $Leases) {
    if ($Selection.artifactEdition -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { throw 'Invalid package edition.' }
    $base = Join-Path $Target.infrastructureRoot "installations/deployments/$($Selection.artifactEdition)"
    $inventoryPath = Join-Path $base 'package-inventory.json'
    if ($Selection.packageInventoryPath -cne $inventoryPath -or
        (Get-AdapterFilePin $inventoryPath $Leases) -cne $Selection.packageInventorySha256) {
        throw 'The adapter inventory does not match the pinned edition.'
    }
    $inventory = Read-ActivationMap $inventoryPath
    $packages = @($Selection.packages)
    if (!$packages.Count -or (Compare-Object $packages @($inventory.roots) -CaseSensitive)) { throw 'Package roots differ from the inventory.' }
    $files = $inventory.files
    $root = Join-Path $base 'packages'
    Assert-PlainGenerationPath $root
    $seen = 0
    $directories=[Collections.Generic.Stack[string]]::new()
    $directories.Push($root)
    while ($directories.Count) {
        $folder=$directories.Pop()
        Assert-PlainGenerationPath $folder
        foreach ($item in [IO.DirectoryInfo]::new($folder).EnumerateFileSystemInfos()) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked package entry '$($item.FullName)'." }
            if ($item -is [IO.DirectoryInfo]) { $directories.Push($item.FullName); continue }
            $stream=[IO.File]::Open($item.FullName,'Open','Read','Read')
            try {
                $digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream))
                if (!$files.Contains($item.FullName) -or $digest -ine $files[$item.FullName]) {
                    throw "Unexpected or modified adapter file '$($item.FullName)'."
                }
                if ($null -ne $Leases) { $Leases.Add($stream); $stream=$null }
            } finally { if ($stream) { $stream.Dispose() } }
            $seen++
        }
    }
    if (!$seen -or $seen -ne $files.get_Count()) { throw 'Missing adapter files.' }
    $byKey = [ordered]@{}
    foreach ($package in $packages) {
        $relative = [IO.Path]::GetRelativePath($root,$package).Replace('\','/')
        if ($relative -cnotmatch '^([a-z0-9][a-z0-9-]*)/(codex|claude)$' -or
            $package -cne (Join-Path $root $relative) -or $byKey.Contains($relative)) { throw 'Unexpected or duplicate adapter path.' }
        $profile,$agent = $relative.Split('/')
        $manifest = Read-ActivationMap (Join-Path $package 'void-package.json')
        $runtime = Read-ActivationMap (Join-Path $package 'project-binding/runtime.json')
        if ($manifest.profileId -cne $profile -or $manifest.agentId -cne $agent -or
            $manifest.platformVersion -cne $Selection.platformVersion -or $manifest.profileRevision -cne $Selection.profileRevision -or
            $manifest.workplace.revision -cne $Selection.workplaceRevision -or
            $runtime.sourceRoot -ine $Target.infrastructureRoot -or $runtime.profileId -cne $profile -or
            $runtime.commandRoot -ine (Join-Path $package 'project-binding') -or $runtime.bindingsPath -ine $Selection.bindingsPath -or
            $runtime['excludeProjectSkills'] -or $runtime['capabilityIds']) { throw "Adapter identity or selection mismatch for '$relative'." }
        $byKey[$relative] = $package
    }
    Assert-VoidAgentSelectablePackages $Selection
    return $byKey
}

function Get-AdapterBinding($Target,$Selection) {
    Import-Module (Join-Path $modules 'VoidAgent.Workplace/VoidAgent.Workplace.psm1')
    $definitions = Join-Path $Selection.packages[0] 'project-binding/scripts/runtime'
    $params = @{
        WorkplacePath=$Target.root; BindingsPath=$Selection.bindingsPath
        ProfilesPath=(Join-Path $definitions 'profiles'); WorkplacesPath=(Join-Path $definitions 'workplaces')
        PackageRoot=@($Selection.packages)
    }
    $resolved = Resolve-VoidAgentWorkplaceBinding @params
    if ($resolved.status -cne 'workplace_bound' -or !$resolved.packages.checked -or
        $resolved.platformVersion -cne $Selection.platformVersion -or $resolved.profileRevision -cne $Selection.profileRevision -or
        $resolved.workplaceRevision -cne $Selection.workplaceRevision -or
        ($Selection['workplaceId'] -and $resolved.workplaceId -cne $Selection.workplaceId) -or
        !$resolved.members.Count -or $resolved.members.Count * 2 -ne $Selection.packages.Count) {
        throw "Expected both adapters for every member of the selected workplace ($($resolved.status))."
    }
    return $resolved
}

function Get-AdapterLinkTarget([string]$Path) {
    Assert-PlainGenerationPath ([IO.Path]::GetDirectoryName($Path))
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Ignore
    if (!$item) {
        if ([IO.DirectoryInfo]::new($Path).LinkTarget) { throw "Invalid native link at '$Path'." }
        return ''
    }
    if ($item.LinkType -cne 'Junction' -or !$item.PSIsContainer -or !$item.LinkTarget) {
        throw "Only an existing managed junction can be switched at '$Path'."
    }
    return [IO.Path]::GetFullPath($item.LinkTarget)
}

function Assert-AdapterLinks($Rows,[string]$Side) {
    foreach ($row in $Rows) {
        if ((Get-AdapterLinkTarget $row.path) -ine $row[$Side]) { throw "Unexpected native link at '$($row.path)'." }
    }
}


# Retiring the historical deployment adapter never grants deployment/1.
function Get-AdapterRetirement($Manifest,[string]$Key) {
    $caps=@($Manifest.capabilities | Where-Object id -CEQ 'workspace-deployment')
    $skills=@($Manifest.skills -ceq 'void-workspace-deployment')
    $contracts=@($Manifest.contracts -ceq 'void.workspace-deployment/1')
    if (!$caps.Count -and !$skills.Count -and !$contracts.Count) { return }
    if ($caps.Count -ne 1 -or $caps[0].version -cne '1' -or $skills.Count -ne 1 -or $contracts.Count -ne 1) {
        throw "Incomplete or unsupported legacy deployment selection for '$Key'."
    }
    [ordered]@{key=$Key; capability='workspace-deployment/1'; skill=$skills[0]; contract=$contracts[0]}
}

function Assert-AdapterRetirements($Snapshot,$Plan) {
    # Preserve empty arrays and singletons. Piping an empty list to JSON emits no bytes.
    if (!$Plan.Contains('retirements') -or
        (ConvertTo-Json -InputObject $Snapshot.retirements -Compress) -cne (ConvertTo-Json -InputObject $Plan.retirements -Compress)) {
        throw 'The reviewed adapter retirements changed.'
    }
}

function Get-AdapterReplacement($Manifest,[string]$Key) {
    $caps=@($Manifest.capabilities | Where-Object id -In 'workspace-cleanup','build-artifacts')
    $skills=@($Manifest.skills | Where-Object { $_ -in 'void-workspace-cleanup','void-build-artifacts' })
    $contracts=@($Manifest.contracts -match '^void\.(workspace-cleanup|build-artifacts)/')
    if (!$caps.Count -and !$skills.Count -and !$contracts.Count) { return }
    $from=[ordered]@{capability='workspace-cleanup/2'; skill='void-workspace-cleanup'
        contracts=@('void.workspace-cleanup/1','void.workspace-cleanup/2')}
    $to=[ordered]@{capability='build-artifacts/1'; skill='void-build-artifacts'; contracts=@('void.build-artifacts/1')}
    $legacy=$caps.Count -eq 1 -and $caps[0].id -ceq 'workspace-cleanup'
    $expected=if ($legacy) { $from } else { $to }
    if ($caps.Count -ne 1 -or "$($caps[0].id)/$($caps[0].version)" -cne $expected.capability -or
        $skills.Count -ne 1 -or $skills[0] -cne $expected.skill -or
        (Compare-Object $expected.contracts $contracts -CaseSensitive) -or
        @($Manifest.contracts -ceq 'void.validation-workspace/1').Count -ne 1) {
        throw "Incomplete or unsupported build artifact selection for '$Key'."
    }
    if ($legacy) { [ordered]@{key=$Key; from=$from; to=$to} }
}

function Get-AdapterChangeRules($Snapshot,$Plan,[switch]$Rollback) {
    # An applied plan from before a migration must have preserved that selection.
    # Its journal permits rollback only. Never use missing fields to admit Apply.
    $keepCleanup=$Rollback -and !$Plan.Contains('replacements')
    $keepDeployment=$keepCleanup -and !$Plan.Contains('retirements')
    if (!$keepDeployment) { Assert-AdapterRetirements $Snapshot $Plan }
    if (!$keepCleanup -and (!$Plan.Contains('replacements') -or
        (ConvertTo-Json -InputObject $Snapshot.replacements -Compress -Depth 8) -cne
        (ConvertTo-Json -InputObject $Plan.replacements -Compress -Depth 8))) {
        throw 'The reviewed adapter replacements changed.'
    }
    return @{KeepCleanup=$keepCleanup; KeepDeployment=$keepDeployment}
}

function Get-AdapterSnapshot($Target, $Selection, $Leases, [switch]$Recovering, [switch]$Rollback) {
    $root=$Target.infrastructureRoot
    $controls=[ordered]@{}
    $warnings=[Collections.Generic.List[string]]::new()
    $retirements=[Collections.Generic.List[object]]::new()
    $replacements=[Collections.Generic.List[object]]::new()
    $registry=Join-Path $root 'registry/activations.json'
    $controls[$registry] = Get-AdapterFilePin $registry $Leases
    $index = Read-ActivationIndex $registry
    $owner = $index.activations[$Target.id]
    $scope=[ordered]@{}
    $scope[$Target.id]=$owner
    if ($owner.type -cne 'workspace' -or $owner.activationPath -ine $Target.activationPath -or
        $Selection.infrastructureRoot -ine $root -or $Selection.workplacePath -ine $Target.root -or
        ($Selection['id'] -and $Selection.id -cne $Target.id) -or ($Selection['type'] -and $Selection.type -cne 'workspace') -or
        $Selection.sourceCommit -cnotmatch '^[0-9a-f]{40}$' -or $Selection['sourceAmendment'] -or
        $Selection.platformVersion -cne (Read-ActivationMap (Join-Path $root 'version.json')).version) {
        throw 'This update requires the registered workspace, its original source pin and the same platform revision.'
    }
    Assert-VawWritableGeneration $root
    foreach ($file in 'installations/installation.json','installations/maintenance-window.json') {
        $path=Get-ActivationPath (Join-Path $root $file)
        $controls[$path]=if ([IO.File]::Exists($path)) { Get-AdapterFilePin $path $Leases } else { 'absent' }
    }
    foreach ($path in Get-VoidAgentRegistryPaths $Selection) {
        $controls[$path]=Get-AdapterFilePin $path $Leases
    }
    $packages=Test-AdapterInventory $Target $Selection $Leases
    $binding=Get-AdapterBinding $Target $Selection
    if ($binding.PSObject.Properties['governance']) {
        foreach ($entry in $binding.governance.authority) {
            $controls[$entry.path]=Get-AdapterFilePin $entry.path $Leases
        }
    }
    if ($Selection['policySource']) {
        $policy=Resolve-VoidAgentContainedPath -Root (Join-Path $Target.root '.governance') -RelativePath $Selection.policySource
        $controls[$policy]=Get-AdapterFilePin $policy $Leases
        if ($controls[$policy] -ine $Selection.policySha256) { throw 'The selected workspace policy changed.' }
    }
    $authority = Join-Path (Split-Path -Parent $Selection.bindingsPath) 'workplace-bindings.json'
    foreach ($file in @($controls.Keys)) {
        if ($file -ine $authority -and [IO.Path]::GetFileName($file) -ceq 'workplace-bindings.json') {
            $mirror = @((Read-ActivationMap $file).workplaceBindings | Where-Object workplaceId -CEQ $binding.workplaceId)
            if ($mirror.Count -ne 1 -or $mirror[0].workplaceRevision -cne $binding.workplaceRevision) {
                $warnings.Add('A passive registry has a different workplace pin. This refresh uses the active binding and preserves all mirrors.')
            }
        }
    }

    # Only definitions already present in the selected packages are inputs.
    # A live governance folder can also contain history, scripts and retired policy.
    $runtime=Join-Path $Selection.packages[0] 'project-binding/scripts/runtime'
    $definitions=[ordered]@{}
    foreach ($family in 'profiles','workplaces') {
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $runtime $family) -File -Recurse -Force | Sort-Object FullName) {
            $relative=[IO.Path]::GetRelativePath($runtime,$file.FullName)
            if ($file.Name -ieq 'worktree-closure.json' -or $file.Extension -in '.db','.sqlite','.sqlite3') {
                throw 'The selected definitions contain private state or a retired policy.'
            }
            $hash=Get-VoidAgentFileHash $file.FullName
            $definitions[$relative]=$hash
            $paths=@((Join-Path $Target.root ".governance/$relative"))
            if ($family -eq 'profiles') { $paths+=Join-Path $root $relative }
            foreach ($path in $paths) {
                $controls[$path]=Get-AdapterFilePin $path $Leases
                if ($controls[$path] -cne $hash) { throw "The admitted definition '$relative' changed. A revision migration is required." }
            }
        }
    }
    $rows = @(foreach ($member in $binding.members | Sort-Object profileId) {
        $repo=Get-ActivationPath $member.repositoryRoot
        $profile=$member.profileId
        if ([IO.Path]::GetDirectoryName($repo) -ine $Target.root -or $profile -cnotmatch '^[a-z0-9][a-z0-9-]*$') {
            throw 'A workplace member is outside its registered root.'
        }
        $state=Get-VawProjectState $repo
        if ($state -ine (Join-Path $repo '.governance/state') -or [IO.File]::Exists((Join-Path $state 'project-setup.json'))) {
            throw 'A member has a legacy or independent setup.'
        }
        if ($null -ne $Leases) {
            foreach ($file in 'activation.lock','project-setup.lock') { Add-AdapterLock $Leases (Join-Path $state $file) }
        }
        foreach ($file in '.governance/profile.json','.governance/state/activation.json','.git/config') {
            $path=Join-Path $repo $file
            $controls[$path]=Get-AdapterFilePin $path $Leases
        }
        $identity=Get-VoidAgentProjectIdentity -RepositoryRoot $repo -InfrastructureRoot $root
        $locator=Join-Path $state 'activation.json'
        $project=Read-ActivationMap $locator
        $registration=$index.activations[$identity.id]
        $scope[$identity.id]=$registration
        if ($identity.profileId -cne $profile -or $registration['type'] -cne 'project' -or
            $registration['activationPath'] -ine $locator -or $project['kind'] -cne 'locator' -or
            $project['id'] -cne $identity.id -or $project['infrastructureRoot'] -ine $root -or
            $project['projectPath'] -ine $repo -or $project['packages'] -or
            ($registration['workspaceId'] -and $registration.workspaceId -cne $Target.id)) { throw "Member identity mismatch for '$profile'." }
        foreach ($entry in $owner,$registration) {
            if ($entry['paused'] -or $entry['skillsDisabled'] -or $entry['deleted'] -or $entry['deletionId']) {
                throw "The workspace or member '$profile' is unavailable."
            }
        }
        if (!$Recovering) { Assert-VoidAgentActivationAllowsWork -Path $repo -RuntimeRoot $root }
        foreach ($agent in 'codex','claude') {
            $key="$profile/$agent"
            $package=$packages[$key]
            if (!$package) { throw "Missing package for '$key'." }
            $manifest=Read-ActivationMap (Join-Path $package 'void-package.json')
            if ($manifest.workplace.id -cne $binding.workplaceId) { throw 'Wrong workplace in adapter package.' }
            $retired=Get-AdapterRetirement $manifest $key
            if ($retired) { $retirements.Add($retired) }
            $replacement=Get-AdapterReplacement $manifest $key
            $capabilities=@($manifest.capabilities.id)
            if ($replacement) {
                $replacements.Add($replacement)
                if (!$Recovering -and !$Rollback) { $capabilities+='build-artifacts' }
            }
            Assert-VoidAgentPackagePolicy -RuntimeRoot $root -Path $repo -Agents $agent -Capabilities $capabilities -Replace
            $folder=if ($agent -ceq 'codex') { '.agents' } else { '.claude' }
            [ordered]@{ key=$key; repository=$repo; path=(Join-Path $repo "$folder/skills"); before=$package }
        }
    })
    if ($rows.Count -ne $packages.get_Count()) { throw 'Incomplete workspace adapter matrix.' }
    return [ordered]@{ inputs=$controls; rows=$rows; definitions=$definitions; warnings=$warnings.ToArray()
        retirements=$retirements.ToArray(); replacements=$replacements.ToArray()
        registration=(Get-AdapterDigest (Get-AdapterBytes $scope)) }
}

function Assert-AdapterManifestChange($Old,$New,[string]$Key,[switch]$KeepDeployment,[switch]$KeepCleanup) {
    $expected=[ordered]@{capabilities=$Old.capabilities; skills=$Old.skills; contracts=$Old.contracts; workplace=$Old.workplace}
    if (!$KeepDeployment -and (Get-AdapterRetirement $Old $Key)) {
        $expected.capabilities=@($Old.capabilities | Where-Object id -CNE 'workspace-deployment')
        $expected.skills=@($Old.skills -cne 'void-workspace-deployment')
        $expected.contracts=@($Old.contracts -cne 'void.workspace-deployment/1')
    }
    $change=Get-AdapterReplacement $Old $Key
    if (!$KeepCleanup -and $change) {
        $expected.capabilities=@(foreach ($entry in $expected.capabilities) {
            if ($entry.id -ceq 'workspace-cleanup') { [ordered]@{id='build-artifacts';version='1'} }
            else { $entry }
        })
        $expected.skills=@((@($expected.skills -cne $change.from.skill) + $change.to.skill) | Sort-Object)
        $other=@($expected.contracts | Where-Object { $_ -cnotin $change.from.contracts })
        $expected.contracts=@(($other + $change.to.contracts) | Sort-Object)
    }
    foreach ($property in $expected.Keys) {
        if ((ConvertTo-Json -InputObject $expected[$property] -Depth 64 -Compress) -cne
            (ConvertTo-Json -InputObject $New[$property] -Depth 64 -Compress)) {
            throw "Adapter-only replacement cannot change '$property' for '$Key'."
        }
    }
}

function Test-AdapterCandidate($Target,$Snapshot,$Next,$Leases,[switch]$KeepDeployment,[switch]$KeepCleanup) {
    $byKey=Test-AdapterInventory $Target $Next $Leases
    if ($byKey.get_Count() -ne $Snapshot.rows.Count) { throw 'Unexpected candidate package count.' }
    foreach ($row in $Snapshot.rows) {
        $candidate=$byKey[$row.key]
        if (!$candidate) { throw "Missing replacement for '$($row.key)'." }
        $old=Read-ActivationMap (Join-Path $row.before 'void-package.json')
        $new=Read-ActivationMap (Join-Path $candidate 'void-package.json')
        Assert-AdapterManifestChange $old $new $row.key -KeepDeployment:$KeepDeployment -KeepCleanup:$KeepCleanup
        if (!$KeepDeployment -and [IO.Path]::Exists((Join-Path $candidate 'void-workspace-deployment'))) {
            throw "Candidate '$($row.key)' still exposes the retired workspace deployment adapter."
        }
        if (!$KeepCleanup) {
            $skill=Join-Path $candidate 'void-build-artifacts'
            $selected='void-build-artifacts' -cin $new.skills
            if ([IO.Path]::Exists((Join-Path $candidate 'void-workspace-cleanup')) -or
                [IO.Path]::Exists($skill) -ne $selected -or ($selected -and ![IO.File]::Exists((Join-Path $skill 'SKILL.md')))) {
                throw "Candidate '$($row.key)' has inconsistent build artifact skills."
            }
        }
        $runtime=Join-Path $candidate 'project-binding/scripts/runtime'
        $count=0
        foreach ($family in 'profiles','workplaces') {
            foreach ($file in Get-ChildItem -LiteralPath (Join-Path $runtime $family) -File -Recurse -Force) {
                $relative=[IO.Path]::GetRelativePath($runtime,$file.FullName)
                if ($Snapshot.definitions[$relative] -cne (Get-VoidAgentFileHash $file.FullName)) { throw "Unapproved definition '$relative'." }
                $count++
            }
        }
        if ($count -ne $Snapshot.definitions.get_Count()) { throw 'Incomplete candidate definitions.' }
        $row['after']=$candidate
    }
}

function Get-AdapterJournal([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -ErrorAction Stop)) { return @{status='initial'; hash=''; planId=''} }
    $bytes=[IO.File]::ReadAllBytes((Get-ActivationPath $Path))
    $state=[Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -AsHashtable -DateKind String
    if ($state.status -cnotin 'applying','rolling_back','applied','rolled_back','recovered' -or $state.planId -cnotmatch '^[0-9a-f]{64}$') {
        throw 'Unrecognized adapter journal. Inspect the previous operation.'
    }
    $state['hash']=Get-AdapterDigest $bytes
    return $state
}

function Set-AdapterJournal($Context,$Previous,[string]$Status) {
    $bytes=Get-AdapterBytes ([ordered]@{status=$Status;planId=$Context.planId})
    Write-AdapterRecord $Context.journal $bytes $Previous.hash
    return @{status=$Status;planId=$Context.planId;hash=(Get-AdapterDigest $bytes)}
}


function New-AdapterPlan($Context,$Snapshot,$Selection,[byte[]]$Before,$Review,$Leases) {
    $target=$Context.target
    $root=$target.infrastructureRoot
    $edition='a-' + [guid]::NewGuid().ToString('N').Substring(0,16)
    $generation=Get-ActivationPath (Join-Path $root "installations/deployments/$edition")
    if ([IO.Path]::Exists($generation)) { throw 'Candidate generation already exists.' }
    $runtime=Join-Path $Selection.packages[0] 'project-binding/scripts/runtime'
    $arguments=@('-NoProfile','-NonInteractive','-File',(Join-Path $root 'scripts/prepare-workplace-update.ps1'),
        '-ActivationPath',$target.activationPath,'-DestinationRoot',$generation,
        '-ProfilesPath',(Join-Path $runtime 'profiles'),'-WorkplacesPath',(Join-Path $runtime 'workplaces'))
    $output=@(& pwsh @arguments)
    $receipt=($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 64
    if ($LASTEXITCODE -or $receipt.status -cne 'prepared' -or $receipt.activationSha256 -cne (Get-AdapterDigest $Before)) {
        throw "Adapter preparation failed. $($receipt['message'])"
    }
    $next=[Text.Encoding]::UTF8.GetString($Before).TrimStart([char]0xfeff) | ConvertFrom-Json -AsHashtable -DateKind String -Depth 96
    foreach ($field in 'packages','packageInventoryPath','packageInventorySha256') { $next[$field]=$receipt.selection[$field] }
    $next.artifactEdition=$edition
    $next.sourceCommit=$Review.to.sourceCommit
    $next['evidence']=$generation
    Test-AdapterCandidate $target $Snapshot $next $Leases
    # Exercise each installed discovery path in a separate process so no modules
    # or profile state from the source runspace can satisfy the probe.
    $proof=@(foreach ($row in $Snapshot.rows) {
        $profile,$agent=$row.key.Split('/')
        $command=Join-Path $row.after 'project-binding/scripts/skills.ps1'
        $output=@(& pwsh -NoProfile -NonInteractive -File $command -Action list -Agent $agent -RepositoryPath $row.repository -Json)
        $skills=($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 64
        if ($LASTEXITCODE -or !$skills['complete'] -or $skills.profileId -cne $profile -or
            $skills.profileRevision -cne $next.profileRevision -or !$skills.skills.Count -or $skills.lifecycle.paused -or !$skills.lifecycle.skillsEnabled) {
            throw "The installed discovery probe failed for '$($row.key)'. $($skills['message']) $($skills['status'])"
        }
        [ordered]@{key=$row.key; skills=$skills.skills.Count}
    })
    Assert-AdapterLinks $Snapshot.rows before
    if ((Get-AdapterSourceHead $root) -cne $next.sourceCommit -or
        (Get-VoidAgentFileHash $target.activationPath) -cne (Get-AdapterDigest $Before)) { throw 'Inputs changed while qualifying adapters.' }
    $plan=[ordered]@{
        contract='vaw.workspace-adapters/1'; id=$target.id; root=$target.root; source=$next.sourceCommit
        checkId=$Review.checkId; generation=$generation; inputs=$Snapshot.inputs; rows=$Snapshot.rows; discovery=$proof
        retirements=$Snapshot.retirements; replacements=$Snapshot.replacements
        previousJournal=(Get-AdapterJournal $Context.journal).hash; registration=$Snapshot.registration
        before=[Convert]::ToBase64String($Before); after=[Convert]::ToBase64String((Get-AdapterBytes $next))
    }
    $bytes=Get-AdapterBytes $plan
    $planId=Get-AdapterDigest $bytes
    [void][IO.Directory]::CreateDirectory($Context.directory)
    $path=Join-Path $Context.directory "$planId.json"
    Write-AdapterRecord $path $bytes ''
    return [ordered]@{ status='prepared'; id=$target.id; checkId=$Review.checkId; planId=$planId; planPath=$path
        generation=$generation; packages=$proof.Count; discovery=$proof; links=$plan.rows; from=$Review.from; to=$Review.to; warnings=$Review.warnings
        retirements=$plan.retirements; replacements=$plan.replacements }
}

# Never expose old and new junctions together. A crash can leave missing links,
# but recovery only accepts the two approved destinations or a missing leaf.
function Set-AdapterSelection($Target,$Rows,$Images,[string]$Side) {
    $path=$Target.activationPath
    $current=Get-VoidAgentFileHash $path
    $wanted=Get-AdapterDigest $Images[$Side]
    if ($current -cnotin @((Get-AdapterDigest $Images.before),(Get-AdapterDigest $Images.after))) {
        throw 'The activation changed outside this transition. Preserve the pending journal.'
    }
    foreach ($row in $Rows) {
        $observed=Get-AdapterLinkTarget $row.path
        if ($observed -and $observed -notin @($row.before,$row.after)) { throw "Foreign native link at '$($row.path)'." }
    }
    foreach ($row in $Rows) {
        $observed=Get-AdapterLinkTarget $row.path
        if (!$observed -or $observed -ieq $row[$Side]) { continue }
        if ($observed -notin @($row.before,$row.after)) { throw 'A native junction was replaced during the switch.' }
        [IO.Directory]::Delete($row.path,$false)
    }
    if ($current -cne $wanted) {
        Write-AdapterRecord $path $Images[$Side] $current
        # After activation switch
    }
    foreach ($row in $Rows) {
        if ((Get-AdapterLinkTarget $row.path) -ieq $row[$Side]) { continue }
        New-Item -ItemType Junction -Path $row.path -Target $row[$Side] -ErrorAction Stop | Out-Null
        # After native link switch
    }
    Assert-AdapterLinks $Rows $Side
    foreach ($row in $Rows) {
        foreach ($relative in 'void-package.json','project-binding/runtime.json','project-binding/vaw.ps1') {
            if ((Get-VoidAgentFileHash (Join-Path $row.path $relative)) -cne (Get-VoidAgentFileHash (Join-Path $row[$Side] $relative))) {
                throw "Native exposure failed for '$($row.key)'."
            }
        }
    }
    if ((Get-VoidAgentFileHash $path) -cne $wanted) { throw 'Selection verification failed.' }
}

function Invoke-AdapterPlan($Context,$Journal,[string]$Mode,$Leases) {
    $target=$Context.target
    $planId=$Context.planId
    $recover=$Mode -eq 'Recover'
    $applying=$Mode -eq 'Apply' -or ($recover -and $Journal.status -ceq 'applying')
    if (($recover -and ($Journal.status -cnotin 'applying','rolling_back' -or $Journal.planId -cne $planId)) -or
        ($Mode -eq 'Rollback' -and ($Journal.status -cne 'applied' -or $Journal.planId -cne $planId))) {
        throw 'The requested operation does not match the workspace journal.'
    }
    $file=Get-ActivationPath (Join-Path $Context.directory "$planId.json")
    $bytes=[IO.File]::ReadAllBytes($file)
    if ((Get-AdapterDigest $bytes) -cne $planId) { throw 'The reviewed adapter plan changed.' }
    $plan=[Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -AsHashtable -DateKind String -Depth 96
    if ($plan.contract -cne 'vaw.workspace-adapters/1' -or $plan.id -cne $target.id -or $plan.root -ine $target.root -or
        ($Mode -eq 'Apply' -and $Journal.hash -cne $plan.previousJournal -and
            !($Journal.status -ceq 'recovered' -and $Journal.planId -ceq $planId))) {
        throw 'This plan is stale or belongs to another workspace.'
    }
    $images=@{}; $selection=@{}
    foreach ($side in 'before','after') {
        $images[$side]=[Convert]::FromBase64String($plan[$side])
        $selection[$side]=[Text.Encoding]::UTF8.GetString($images[$side]).TrimStart([char]0xfeff) | ConvertFrom-Json -AsHashtable -Depth 96 -DateKind String
    }
    $from=if ($applying) { 'before' } else { 'after' }
    $to=if ($applying) { 'after' } else { 'before' }
    # A digest does not grant authority to change other activation fields.
    $after=$selection.after
    if ($after.artifactEdition -cnotmatch '^a-[a-f0-9]{16}$' -or
        $after.artifactEdition -ieq $selection.before.artifactEdition -or
        $plan.generation -cne (Join-Path $target.infrastructureRoot "installations/deployments/$($after.artifactEdition)") -or
        $after.evidence -cne $plan.generation -or $plan.discovery.Count -ne $plan.rows.Count) {
        throw 'This plan does not identify a separate qualified adapter generation.'
    }
    $immutable=@{}
    foreach ($side in 'before','after') {
        $fields=[ordered]@{}
        foreach ($key in $selection[$side].Keys) {
            if ($key -cnotin 'sourceCommit','artifactEdition','packages','packageInventoryPath','packageInventorySha256','evidence') {
                $fields[$key]=$selection[$side][$key]
            }
        }
        $immutable[$side]=Get-AdapterDigest (Get-AdapterBytes $fields)
    }
    if ($immutable.before -cne $immutable.after) { throw 'The plan would alter unrelated activation state.' }
    if (!$recover -and (Get-VoidAgentFileHash $target.activationPath) -cne (Get-AdapterDigest $images[$from])) {
        throw 'The activation no longer matches the reviewed plan.'
    }
    if ($Mode -eq 'Apply' -and (Get-AdapterSourceHead $target.infrastructureRoot) -cne $plan.source) { throw 'The runtime revision changed.' }
    if ($recover) {
        # Requalify the side we are restoring. A broken abandoned candidate
        # or an unrelated registration must not strand a detached workspace.
        $snapshot=Get-AdapterSnapshot $target $selection[$from] $Leases -Recovering
        if ($snapshot.registration -cne $plan.registration) { throw 'The workspace registrations changed during recovery.' }
        $index=Join-Path $target.infrastructureRoot 'registry/activations.json'
        $snapshot.inputs[$index]=$plan.inputs[$index]
        foreach ($row in $snapshot.rows) {
            $approved=@($plan.rows | Where-Object key -CEQ $row.key)
            if ($approved.Count -ne 1 -or $approved[0][$from] -ine $row.before) { throw 'Unexpected recovery package.' }
            $row['before']=$approved[0].before
            $row['after']=$approved[0].after
        }
    } else {
        $snapshot=Get-AdapterSnapshot $target $selection.before $Leases -Rollback:($Mode -eq 'Rollback')
        $rules=Get-AdapterChangeRules $snapshot $plan -Rollback:($Mode -eq 'Rollback')
        Test-AdapterCandidate $target $snapshot $selection.after $Leases @rules
    }
    if ((Get-AdapterDigest (Get-AdapterBytes $snapshot.inputs)) -cne (Get-AdapterDigest (Get-AdapterBytes $plan.inputs))) {
        throw 'The registry, policy, definitions, identities or writer controls changed. Review the installation again.'
    }
    if ((Get-AdapterDigest (Get-AdapterBytes $snapshot.rows)) -cne (Get-AdapterDigest (Get-AdapterBytes $plan.rows)) -or
        $selection.after.sourceCommit -cne $plan.source) { throw 'The approved link matrix changed.' }
    $restored=if ($applying) { 'recovered' } else { 'applied' }
    if ($recover) {
        Set-AdapterSelection $target $snapshot.rows $images $from
        $null=Set-AdapterJournal $Context $Journal $restored
        $status='recovered'
        $to=$from
    } else {
        Assert-AdapterLinks $snapshot.rows $from
        if ($applying -and (Get-AdapterSourceHead $target.infrastructureRoot) -cne $plan.source) {
            throw 'Source revision changed during the final check.'
        }
        if ((Get-VoidAgentFileHash $target.activationPath) -cne (Get-AdapterDigest $images[$from])) {
            throw 'The activation changed during the final check.'
        }
        $progress=if ($applying) { 'applying' } else { 'rolling_back' }
        $pending=Set-AdapterJournal $Context $Journal $progress
        try {
            Set-AdapterSelection $target $snapshot.rows $images $to
            $status=if ($applying) { 'applied' } else { 'rolled_back' }
            $null=Set-AdapterJournal $Context $pending $status
        } catch {
            $failure=$_.Exception.Message
            try {
                Set-AdapterSelection $target $snapshot.rows $images $from
                $null=Set-AdapterJournal $Context $pending $restored
            } catch { throw "Recovery required for plan $planId. $failure $($_.Exception.Message)" }
            throw "Previous adapter selection restored. $failure"
        }
    }
    return [ordered]@{status=$status; id=$target.id; planId=$planId; generation=$selection[$to].artifactEdition
        sourceCommit=$selection[$to].sourceCommit; packages=$snapshot.rows.Count; verifiedLinks=$snapshot.rows.Count}
}


function Invoke-VoidAgentWorkspaceAdapterUpdate {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$Id,
        [Parameter(Mandatory)][ValidateSet('Check','Prepare','Apply','Rollback','Recover')][string]$Mode,
        [string]$CheckId,[string]$PlanId)
    $root=Get-ActivationPath (Split-Path -Parent $modules)
    if (!$IsWindows -or !(Test-Path -LiteralPath (Join-Path $root 'scripts/prepare-workplace-update.ps1')) -or
        $Id -cnotmatch $idPattern -or $Id.EndsWith('.') -or
        (Get-VawStateDirectory $root Selection) -ine (Join-Path $root 'installations') -or
        (Get-VawStateDirectory $root Registry) -ine (Join-Path $root 'registry')) {
        throw 'Adapter transitions require the current Windows source runtime and canonical state directories.'
    }
    $target=Resolve-VoidAgentInstallationTarget -InfrastructureRoot $root -Id $Id
    if ($target.type -cne 'workspace' -or $target.activationPath -ine (Join-Path $target.root '.governance/state/activation.json') -or
        (Get-VawProjectState $target.root) -ine (Split-Path -Parent $target.activationPath)) { throw 'Select a current workspace installation by ID.' }
    $dir=Get-ActivationPath (Join-Path $root "installations/adapter-updates/$Id")
    $context=@{target=$target;directory=$dir;journal=(Join-Path $dir 'state.json');planId=$PlanId}
    $leases=$null
    $review=[ordered]@{id=$Id;root=$target.root;status='blocked';from=@{};to=@{};blockers=@();warnings=@();packages=0}
    try {
        if ($Mode -ne 'Check') {
            $leases=[Collections.Generic.List[IDisposable]]::new()
            foreach ($lock in 'installations/update.lock','registry/activations.lock','registry/deployment-host/Recovery/deployment/writer.lock') {
                $path=Join-Path $root $lock
                if ([IO.Directory]::Exists([IO.Path]::GetDirectoryName($path))) { Add-AdapterLock $leases $path }
            }
            Add-AdapterLock $leases (Join-Path $target.root '.governance/state/activation.lock')
            Add-AdapterLock $leases (Join-Path $target.root '.governance/state/project-setup.lock')
            Assert-VawNoRootMigration $target.root
        }
        $journal=Get-AdapterJournal $context.journal
        if ($journal.status -cin 'applying','rolling_back' -and $Mode -ne 'Recover') {
            throw "Interrupted adapter switch. Use -AdaptersOnly -Recover -PlanId $($journal.planId) for this workspace."
        }
        if ($Mode -in 'Apply','Rollback','Recover') {
            if ($PlanId -cnotmatch '^[a-f0-9]{64}$') { throw 'Specify the exact reviewed adapter plan.' }
            return Invoke-AdapterPlan $context $journal $Mode $leases
        }
        $before=[IO.File]::ReadAllBytes($target.activationPath)
        $active=[Text.Encoding]::UTF8.GetString($before).TrimStart([char]0xfeff) | ConvertFrom-Json -AsHashtable -DateKind String -Depth 96
        $review.from=@{sourceCommit=$active.sourceCommit;platformVersion=$active.platformVersion;generation=$active.artifactEdition}
        $head=Get-AdapterSourceHead $root
        $review.to=@{sourceCommit=$head;platformVersion=$active.platformVersion;workplaceRevision=$active.workplaceRevision;profileRevision=$active.profileRevision}
        $snapshot=Get-AdapterSnapshot $target $active $leases
        Assert-AdapterLinks $snapshot.rows before
        $review.warnings=$snapshot.warnings
        $review.packages=$snapshot.rows.Count
        $review['retirements']=$snapshot.retirements
        $review['replacements']=$snapshot.replacements
        $review['links']=$snapshot.rows
        $stamp=[ordered]@{id=$Id;source=$head;activation=(Get-AdapterDigest $before);inputs=$snapshot.inputs;links=$snapshot.rows;journal=$journal.hash}
        $stamp['retirements']=$snapshot.retirements
        $stamp['replacements']=$snapshot.replacements
        $review['checkId']=(Get-AdapterDigest (Get-AdapterBytes $stamp)).Substring(0,16)
        $review.status=if ($active.sourceCommit -ceq $head) { 'up_to_date' } else { 'update_available' }
        if ($Mode -eq 'Check') { return $review }
        if ($CheckId -cne $review.checkId) { $review.status='check_stale'; return $review }
        if ($review.status -ceq 'up_to_date') { return $review }
        return New-AdapterPlan $context $snapshot $active $before $review $leases
    } catch {
        if ($Mode -ne 'Check') { throw }
        $review.status='blocked'
        $review.blockers=@($_.Exception.Message)
        return $review
    } finally {
        if ($null -ne $leases) {
            for ($i=$leases.Count-1;$i -ge 0;$i--) { $leases[$i].Dispose() }
        }
    }
}
