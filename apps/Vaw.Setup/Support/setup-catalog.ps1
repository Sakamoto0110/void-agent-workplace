# Project compatibility is a view over the authored VAW catalog.
function Read-SetupCatalogJson([string]$Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable -Depth 32
}

function Get-SetupRetirementCatalog {
    $path = Join-Path $runtime 'capabilities/retired.json'
    if (Test-Path -LiteralPath $path -PathType Leaf) { return Read-SetupCatalogJson $path }
    return @{capabilities=@(); skills=@()}
}

function Get-SetupCapabilityState($Definition, $Plan, $Restrictions, [bool]$Required) {
    $id = $Definition.id
    $member = @($Plan.capabilities | Where-Object { $_.id -ceq $id -and $_.version -ceq $Definition.version }) | Select-Object -First 1
    if (Test-VoidAgentCapabilityFreeze -Capability $id -RuntimeRoot $runtime) {
        $reason = if ($id -ceq 'workspace-deployment') {
            'The owner hold freezes deployment mutations. Read-only status and reports are available.'
        } else { 'The VAW runtime has frozen this capability.' }
        return @{state='frozen'; reason=$reason}
    }
    if (!$Plan) {
        if ($Required) { return @{state='available'; reason='Required for project setup.'} }
        return @{state='unavailable'; reason='Discover a project to check its profile and prerequisites.'}
    }
    if (!$member) {
        return @{state='unavailable'; reason="Profile '$($Plan.profileId)' revision $($Plan.profileRevision) does not include $id/$($Definition.version)."}
    }
    if (!$member.available) {
        $reason = switch ($member.reason) {
            'git_required' { 'A Git repository is required.' }
            'configured_remote_required' { 'A configured Git remote is required.' }
            'hosted_remote_required' { 'A hosted Git remote is required.' }
            default { if ($member.reason) { $member.reason } else { 'The project did not satisfy its prerequisites.' } }
        }
        return @{state='unavailable'; reason=$reason}
    }
    if ('readOnly' -cin $Restrictions.policy -or "deny/$id" -cin $Restrictions.policy) {
        return @{state='blocked'; reason='Blocked by project or workspace policy for new installations and changes.'}
    }
    if ($Restrictions.removed) { return @{state='blocked'; reason='The VAW installation is removed or being removed.'} }
    if (!$Restrictions.paused -and !$Restrictions.skillsEnabled) {
        return @{state='blocked'; reason='Show skills for this installation and its parent workspace before changing packages.'}
    }
    if ($Restrictions.paused) { return @{state='blocked'; reason='Resume the paused VAW installation before changing its capabilities.'} }
    return @{state='available'; reason=$(if ($Required) { 'Required for project setup.' } else { '' })}
}

function New-SetupSkillRow($Entry, [string]$Agent, [string]$Origin, [string]$Root, $Requirements,
    [string]$Scope, $Plan, $Restrictions, [hashtable]$Capabilities, [hashtable]$Resources) {
    $name = $Entry.declaredName
    $path = $null
    $description = ''
    $problem = ''
    try {
        $directory = Resolve-VoidAgentContainedPath -Root $Root -RelativePath $Entry.path
        $path = Join-Path $directory 'SKILL.md'
        $description = Read-VoidAgentSkillDescription -Path $path -Name $name
    } catch { $problem = $_.Exception.Message }

    $reason = ''
    $state = 'available'
    $requiredRows = @($Requirements | ForEach-Object { $Capabilities["$($_.id)/$($_.version)"] })
    foreach ($severe in 'retired','frozen','blocked') {
        $affected = @($requiredRows | Where-Object state -CEQ $severe)
        if ($affected.Count) {
            $state = $severe
            $reason = @($affected | ForEach-Object { "$($_.id)/$($_.version) — $($_.reason)" }) -join ' '
            break
        }
    }
    if ($state -eq 'available') {
        if ($Plan -and !$Restrictions.skillsEnabled) {
            $state = 'disabled'
            $reason = 'Skills are disabled for this VAW installation.'
        } elseif ($problem) {
            $state = 'unavailable'
            $reason = $problem
        } elseif ((!$Plan -and $Scope -ceq 'project') -or ($requiredRows.state -contains 'unavailable') -or
            $requiredRows.Count -ne @($Requirements).Count) {
            $state = if ($Plan) { 'incompatible' } else { 'unavailable' }
            $reason = if (!$Plan) { 'Discover a project to check the skill requirements.' } else {
                $missing = @($Requirements | Where-Object { $Capabilities["$($_.id)/$($_.version)"].state -ne 'available' } |
                    ForEach-Object { "$($_.id)/$($_.version)" })
                $detail = @($requiredRows | Where-Object state -EQ 'unavailable' | ForEach-Object reason | Select-Object -Unique)
                if ($detail.Count) { $detail -join ' ' }
                else { "Requires $($missing -join ', ')." }
            }
        } else {
            $missingFiles = @(foreach ($contract in @($Entry.readContracts) + @($Entry.writeContracts) | Sort-Object -Unique) {
                if (!$Resources.ContainsKey($contract)) { "Unresolved contract '$contract'."; continue }
                foreach ($resource in $Resources[$contract]) {
                    if (!(Test-Path -LiteralPath $resource -PathType Leaf)) { "Missing dependency '$resource'." }
                }
            })
            if ($missingFiles.Count) {
                $state = 'unavailable'
                $reason = $missingFiles -join ' '
            }
        }
    }
    if ($state -eq 'available' -and ($requiredRows | Where-Object addition)) {
        $reason = 'Apply adds the required capabilities to the project profile.'
    }
    return [ordered]@{
        key="$Agent/$name/$Origin"; agent=$Agent; name=$name; scope=$Scope;
        description=$description; path=$path; state=$state; reason=$reason;
        required=($Scope -ceq 'platform' -and $name -ceq 'project-binding');
        capabilityIds=@($Requirements | ForEach-Object id); readContracts=@($Entry.readContracts); writeContracts=@($Entry.writeContracts)
    }
}

function Add-SetupCatalogResources([hashtable]$Resources, $Definitions, [string]$Root) {
    foreach ($def in $Definitions) {
        for ($i=0; $i -lt @($def.contractIds).Count; $i++) {
            if (!$def.contractIds[$i]) { continue }
            $Resources[$def.contractIds[$i]] = @(
                Resolve-VoidAgentContainedPath -Root $Root -RelativePath $def.contractPaths[$i]
                foreach ($path in $def.schemaPaths) { Resolve-VoidAgentContainedPath -Root $Root -RelativePath $path }
            )
        }
    }
}

function Get-SetupCatalog($Plan) {
    Import-Module (Join-Path $runtime 'src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1')
    Import-Module (Join-Path $runtime 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
    Import-Module (Join-Path $runtime 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -Scope Local
    $registry = Read-SetupCatalogJson (Join-Path $runtime 'capabilities/registry.json')
    $retired = Get-SetupRetirementCatalog
    # The planner reports missing adapters separately. Only installed manifests
    # contribute shared prerequisites and selectable skills to this catalog.
    $manifests = [ordered]@{}
    foreach ($agent in 'codex','claude') {
        $path = Join-Path $runtime "adapters/$agent/manifest.json"
        if (Test-Path -LiteralPath $path -ErrorAction Stop) {
            $manifests[$agent] = Read-SetupCatalogJson $path
        }
    }
    $requirements = @(Get-VoidAgentRequiredProjectCapabilities)
    $foundation = Read-SetupCatalogJson (Join-Path $runtime 'profiles/local-project/composition.json')
    $restrictions = if ($Plan) { Get-VoidAgentActivationRestrictions -Path $Plan.repositoryRoot -RuntimeRoot $runtime }
    if ($Plan -and (Get-Command Get-VoidAgentOwnerPolicy -ErrorAction SilentlyContinue)) {
        $restrictions.policy = (Get-VoidAgentOwnerPolicy -RuntimeRoot $runtime -Path $Plan.repositoryRoot).effective
    }
    $optional = @(Get-SetupAdditions $Plan)
    if ($optional.Count) {
        $Plan = $Plan.Clone()
        $Plan.capabilities = @($Plan.capabilities) + $optional
    }
    $capabilityRows = @{}
    $resources = @{}
    Add-SetupCatalogResources $resources $registry.capabilities $runtime
    # When a registry retains several versions, prefer the profile's exact resources.
    if ($Plan) {
        $profileDefinitions = @($registry.capabilities | Where-Object {
            $definition = $_
            $Plan.capabilities | Where-Object { $_.id -ceq $definition.id -and $_.version -ceq $definition.version }
        })
        Add-SetupCatalogResources $resources $profileDefinitions $runtime
    }
    foreach ($definition in $registry.capabilities) {
        $isRequired = $definition.id -cin $requirements -and (
            ($Plan -and $definition.version -cin @($Plan.capabilities | Where-Object id -CEQ $definition.id | ForEach-Object version)) -or
            (!$Plan -and $definition.version -cin @($foundation.capabilities | Where-Object id -CEQ $definition.id | ForEach-Object version)))
        $state = Get-SetupCapabilityState $definition $Plan $restrictions $isRequired
        $addition = $definition.id -cin $optional.id -and $state.state -eq 'available'
        if ($addition) { $state.reason = 'Selecting this capability adds it to the project profile on Apply.' }
        $capabilityRows["$($definition.id)/$($definition.version)"] = [ordered]@{
            id=$definition.id; version=$definition.version; addition=$addition; required=$isRequired; state=$state.state; reason=$state.reason
        }
    }
    # Partial coverage of a native skill is invalid. Explain the dependency and
    # exclude the whole group when a prerequisite is unavailable.
    if ($Plan) {
        foreach ($manifest in $manifests.Values) {
            foreach ($skill in $manifest.skills) {
                $group = @($skill.capabilities | ForEach-Object { $capabilityRows["$($_.id)/$($_.version)"] })
                $missing = $group | Where-Object state -CNE 'available' | Select-Object -First 1
                if ($missing) {
                    foreach ($row in $group | Where-Object state -CEQ 'available') {
                        $row.state='blocked'
                        $row.reason="Shared skill '$($skill.declaredName)' also requires $($missing.id)."
                    }
                }
            }
        }
    }
    foreach ($definition in $retired.capabilities) {
        $capabilityRows["$($definition.id)/$($definition.version)"] = [ordered]@{
            id=$definition.id; version=$definition.version; state='retired'; required=$false; reason=$definition.reason
        }
    }
    $skills = @(foreach ($agent in $manifests.Keys) {
        $adapterRoot = Join-Path $runtime "adapters/$agent"
        $manifest = $manifests[$agent]
        foreach ($entry in $manifest.skills) {
            New-SetupSkillRow $entry $agent 'platform' $adapterRoot $entry.capabilities 'platform' $Plan $restrictions $capabilityRows $resources
        }
        foreach ($entry in $retired.skills | Where-Object { $agent -cin $_.agents }) {
            [ordered]@{key="$agent/$($entry.name)/retired"; agent=$agent; name=$entry.name; scope='retired'; description=$entry.description;
                state='retired'; reason=$entry.reason; required=$false; capabilityIds=@($entry.capabilityIds); readContracts=@(); writeContracts=@()}
        }
    })
    if ($Plan) {
        $profileRoot = Split-Path -Parent $Plan.profilePath
        $profile = Read-SetupCatalogJson $Plan.profilePath
        $profileRegistry = Read-SetupCatalogJson (Resolve-VoidAgentContainedPath -Root $profileRoot -RelativePath $profile.adapterRegistry)
        $skills += @(foreach ($entry in $profileRegistry.skills) {
            $contracts = @($entry.readContracts) + @($entry.writeContracts)
            $profileResources = $resources.Clone()
            foreach ($contract in $entry.sharedContracts) {
                $profileResources[$contract.id] = @(
                    Resolve-VoidAgentContainedPath -Root $profileRoot -RelativePath $contract.path
                    foreach ($schemaPath in $contract.schemaPaths) {
                        Resolve-VoidAgentContainedPath -Root $profileRoot -RelativePath $schemaPath
                    }
                )
            }
            $dependencies = @($profileDefinitions | Where-Object {
                @($_.contractIds | Where-Object { $_ -cin $contracts }).Count -gt 0
            } | ForEach-Object { @{id=$_.id; version=$_.version} })
            foreach ($agent in $manifests.Keys) {
                if (!$entry.adapters[$agent]) { continue }
                $definition = @{
                    declaredName=$entry.adapters[$agent].declaredName; path=$entry.adapters[$agent].path;
                    readContracts=@($entry.readContracts); writeContracts=@($entry.writeContracts)
                }
                New-SetupSkillRow $definition $agent $Plan.profilePath $profileRoot $dependencies 'project' $Plan $restrictions $capabilityRows $profileResources
            }
        })
    }
    return [ordered]@{
        status='catalog'; version=(Read-SetupCatalogJson (Join-Path $runtime 'version.json')).version;
        capabilities=@($capabilityRows.Values | Sort-Object id,version);
        skills=@($skills | Sort-Object name,agent,scope)
        policy=@($restrictions.policy | Where-Object { $_ })
        independentSkills=(Get-Command Get-VoidAgentProjectActivationPlan).Parameters.ContainsKey('ExcludedSkill')
    }
}

function Assert-SetupCapabilitiesSelectable([string[]]$Capability) {
    Import-Module (Join-Path $runtime 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -Scope Local
    $retired = @( (Get-SetupRetirementCatalog).capabilities | ForEach-Object id)
    foreach ($id in $Capability) {
        if ($id -ceq 'worktree-closure' -or $id -cin $retired) { throw "Capability '$id' is retired." }
        if ($id -cnotmatch '^[a-z0-9][a-z0-9-]*$') { throw 'Invalid capability ID.' }
        if (Test-VoidAgentCapabilityFreeze -Capability $id -RuntimeRoot $runtime) {
            throw "Capability '$id' is frozen by the VAW runtime."
        }
    }
}
