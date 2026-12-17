# Only the active runtime's standalone profiles can be extended by Setup.
function Get-SetupAdditions($Plan) {
    if (!$Plan -or $request.operation -like 'workspace-members-*' -or
        !$Plan.profilesPath -or $Plan.profilesPath -ne (Join-Path $runtime 'profiles') -or
        !(Get-Command Copy-VoidAgentProjectDefinition -ErrorAction SilentlyContinue)) { return }
    $workspace = Join-Path (Get-VawProjectState (Split-Path -Parent $Plan.repositoryRoot)) 'activation.json'
    if ((Test-Path -LiteralPath $workspace -PathType Leaf) -and (Read-SetupCatalogJson $workspace).packages) { return }
    $managed = Join-Path $runtime 'profiles/managed-project/composition.json'
    if (!(Test-Path -LiteralPath $managed -PathType Leaf)) { return }
    $names = @($Plan.capabilities | ForEach-Object id)
    Get-VoidAgentCapabilityAvailability -CompositionPath $managed -HasGit -RemoteIdentity $Plan.remoteIdentity |
        Where-Object { $_.id -cnotin $names -and $_.id -cnotin 'workspace-deployment','deployment','worktree-closure' }
}

function Get-SetupDefinitionHash([string]$Path) {
    $root = Split-Path -Parent $Path
    $files = foreach ($file in Get-ChildItem -LiteralPath $root -Force -Recurse -File | Sort-Object FullName) {
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'A linked profile file cannot be reviewed.' }
        [IO.Path]::GetRelativePath($root,$file.FullName) + '=' + (Get-FileHash -LiteralPath $file.FullName).Hash
    }
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($files -join '|'))))
}

function Get-SetupSelectionPlan($Foundation, [hashtable]$Options, [string[]]$Selected) {
    Import-Module (Join-Path $runtime 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -Scope Local
    Assert-SetupCapabilitiesSelectable $Selected
    $new = @($Selected | Where-Object { $_ -cnotin $Foundation.capabilities.id } | Sort-Object -Unique)
    $changes = @()
    $inputOptions = $Options.Clone()
    $inputOptions.Capability = $Selected
    $inputOptions.ProfileId = $Foundation.profileId
    $inputOptions.ProfileRevision = $Foundation.profileRevision
    $inputOptions.Remove('DefaultLocalProfile')
    $source = $Foundation.profilePath
    $template = $Foundation.profileId -cin 'local-project','managed-project'
    $identity = if (Get-Command Get-VoidAgentProjectIdentity -ErrorAction SilentlyContinue) {
        Get-VoidAgentProjectIdentity -RepositoryRoot $Foundation.repositoryRoot -InfrastructureRoot $runtime
    }
    if ($identity -and $template -and $Foundation.profilesPath -eq (Join-Path $runtime 'profiles')) {
        $source = Join-Path $runtime "profiles/$($identity.profileId)/profile.json"
    }
    $hash = Get-SetupDefinitionHash $source
    $definition = Read-SetupCatalogJson $source
    $directory = Split-Path -Parent $source
    $file = Resolve-VoidAgentContainedPath -Root $directory -RelativePath $definition.composition
    if ($new.Count) {
        $allowed = @(Get-SetupAdditions $Foundation | Where-Object available)
        if (@($new | Where-Object { $_ -cnotin $allowed.id }).Count) { throw 'This selection is outside the supported project profile.' }
        $base = Read-SetupCatalogJson $file
        $changes = @($allowed | Where-Object { $_.id -cin $new -and $_.id -cnotin $base.capabilities.id } |
            ForEach-Object { [ordered]@{id=$_.id; version=$_.version} })
        $script:draftRoot = [IO.Directory]::CreateTempSubdirectory('vaw-profile-').FullName
        $target = Join-Path $script:draftRoot $Foundation.profileId
        Copy-VoidAgentProjectDefinition -Source $directory -Destination $target -TemplateId $definition.id -ProfileId $Foundation.profileId
        $draftFile = Join-Path $target $definition.composition
        $draft = Read-SetupCatalogJson $draftFile
        $draft.capabilities = @($draft.capabilities) + $changes
        Write-VoidAgentJsonFile -Path $draftFile -Value $draft -Depth 64 | Out-Null
        $inputOptions.ProfilesPath = $script:draftRoot
    }
    $plan = Get-VoidAgentProjectActivationPlan @inputOptions
    if ((!$new.Count -and $plan.profilePath -ne $Foundation.profilePath) -or $plan.bindingKind -cne $Foundation.bindingKind -or
        $plan.remoteIdentity -cne $Foundation.remoteIdentity -or $hash -cne (Get-SetupDefinitionHash $source)) {
        throw 'The project or profile changed during discovery. Review again.'
    }
    $plan.definitionPath = $source
    $plan.definitionHash = $hash
    $plan.profileAdditions = @($changes | ForEach-Object id)
    if ($new.Count) {
        $script:profileEdit = @{path=$file; additions=$changes; template=$template; identity=$identity; source=$source}
    }
    Add-SetupAdapterCatalogs $plan
    $plan.profilePath = $Foundation.profilePath
    $plan.profilesPath = $Foundation.profilesPath
    return $plan
}

function Invoke-SetupProfileApply($Plan, [hashtable]$Options) {
    Import-Module (Join-Path $runtime 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -Scope Local
    $edit = $script:profileEdit
    if (!$edit) { return Invoke-Vaw 'Activate.ps1' $Options }
    if (!$request.reviewToken) { throw 'Review the profile additions before applying them.' }
    if ($edit.template) { $Options.ProfilesPath = $script:draftRoot }
    $lease = [Threading.Mutex]::new($false, "VAW-profile-$($Plan.profileId)")
    if (!$lease.WaitOne(0)) { $lease.Dispose(); throw 'Another profile edit is in progress. Review again.' }
    try {
        if ($Plan.definitionHash -cne (Get-SetupDefinitionHash $edit.source)) { throw 'Profile changed. Review again.' }
        $saved = $null
        $result = $null
        try {
            if ($edit.additions.Count -and (!$edit.template -or $edit.identity)) {
                $saved = [IO.File]::ReadAllBytes($edit.path)
                $composition = Read-SetupCatalogJson $edit.path
                $composition.capabilities = @($composition.capabilities) + $edit.additions
                Write-VoidAgentJsonFile -Path $edit.path -Value $composition -Depth 64 | Out-Null
                $written = (Get-FileHash -LiteralPath $edit.path).Hash
            }
            $result = Invoke-Vaw 'Activate.ps1' $Options
            return $result
        } finally {
            if ($result.status -ne 'completed' -and $saved -and $written -and (Get-FileHash -LiteralPath $edit.path).Hash -ceq $written) {
                $restore = $edit.path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
                [IO.File]::WriteAllBytes($restore,$saved)
                [IO.File]::Move($restore,$edit.path,$true)
            }
        }
    } finally { $lease.ReleaseMutex(); $lease.Dispose() }
}
