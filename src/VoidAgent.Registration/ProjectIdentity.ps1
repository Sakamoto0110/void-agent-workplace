# The project owns a small, machine-local locator. VAW owns the complete definition.
function Read-ProjectIdentity([string]$Root, [string]$Infrastructure, [string]$Id) {
    $path = Get-ActivationPath (Join-Path $Root '.governance/profile.json')
    if (!(Test-Path -LiteralPath $path)) { return }
    $value = Read-ActivationMap $path
    if ($value['schemaVersion'] -ne 1 -or $value['id'] -cnotmatch $idPattern -or
        $value['profileId'] -cnotmatch '^[a-z0-9][a-z0-9-]*$' -or ($Id -and $value.id -cne $Id) -or
        !$value['infrastructureRoot'] -or !(Get-ActivationPath $value.infrastructureRoot).Equals($Infrastructure,$pathComparison)) {
        throw "The project identity at '$path' does not match this VAW registration. Check the project ID and runtime."
    }
    return $value
}

function Get-VoidAgentProjectIdentity {
    param([Parameter(Mandatory)][string]$RepositoryRoot, [Parameter(Mandatory)][string]$InfrastructureRoot)
    $root = Get-ActivationPath $RepositoryRoot
    $vaw = Get-ActivationPath $InfrastructureRoot
    $identity = Read-ProjectIdentity $root $vaw
    if (!$identity) { return }
    $definition = Get-ActivationPath (Join-Path $vaw "profiles/$($identity.profileId)/profile.json")
    if (!(Test-Path -LiteralPath $definition -PathType Leaf) -or (Read-ActivationMap $definition)['id'] -cne $identity.profileId) {
        throw "The VAW profile '$definition' is missing or has a different ID."
    }
    $profile = Read-ActivationMap $definition
    foreach ($field in 'composition','adapterRegistry') {
        $file = Resolve-VoidAgentContainedPath -Root (Split-Path -Parent $definition) -RelativePath $profile[$field]
        $part = Read-ActivationMap $file
        if ($part['profileId'] -cne $identity.profileId -or $part['profileRevision'] -cne $profile.revision) {
            throw "The VAW profile and $field differ in identity or revision."
        }
    }
    return $identity
}

function Copy-VoidAgentProjectDefinition {
    param([string]$Source, [string]$Destination, [string]$TemplateId, [string]$ProfileId, [string]$DisplayName)
    $sourceRoot = Get-ActivationPath $Source
    $target = Get-ActivationPath $Destination
    if (Test-Path -LiteralPath $target) { throw "Profile destination already exists at '$target'." }
    $document = Read-ActivationMap (Join-Path $sourceRoot 'profile.json')
    if ($document['id'] -cne $TemplateId) { throw "Profile ID differs from '$TemplateId' at '$sourceRoot'." }
    $composition = Resolve-VoidAgentContainedPath -Root $sourceRoot -RelativePath $document.composition
    $registry = Resolve-VoidAgentContainedPath -Root $sourceRoot -RelativePath $document.adapterRegistry
    foreach ($file in $composition,$registry) {
        $part = Read-ActivationMap $file
        if ($part['profileId'] -cne $TemplateId -or $part['profileRevision'] -cne $document['revision']) {
            throw "Profile identity or revision mismatch in '$file'."
        }
    }
    $parent = [IO.Path]::GetDirectoryName($target)
    $stage = Join-Path $parent ('.profile-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($stage) | Out-Null
    try {
        foreach ($file in Get-ChildItem -LiteralPath $sourceRoot -Force -Recurse) {
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint -or $file.Name -in '.git','.local') {
                throw "A profile cannot contain linked or private runtime paths: '$($file.FullName)'."
            }
            if ($file.PSIsContainer -or $file.Name -eq 'worktree-closure.json') { continue }
            $relative = [IO.Path]::GetRelativePath($sourceRoot,$file.FullName)
            $output = Join-Path $stage $relative
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($output)) | Out-Null
            if ($TemplateId -cne $ProfileId -and $file.FullName -in $composition,$registry,(Join-Path $sourceRoot 'profile.json')) {
                $part = Read-ActivationMap $file.FullName
                if ($relative -eq 'profile.json') {
                    $part.id = $ProfileId
                    if ($DisplayName) { $part.displayName = $DisplayName }
                } else { $part.profileId = $ProfileId }
                Write-VoidAgentJsonFile -Path $output -Value $part -Depth 64 | Out-Null
            } else { [IO.File]::Copy($file.FullName,$output) }
        }
        [IO.Directory]::Move($stage,$target)
    } finally {
        if ((Test-Path -LiteralPath $stage) -and (Get-ActivationPath $stage) -eq $stage -and
            [IO.Path]::GetDirectoryName($stage) -eq $parent -and [IO.Path]::GetFileName($stage) -cmatch '^\.profile-[0-9a-f]{32}$') {
            Remove-Item -LiteralPath $stage -Recurse -Force
        }
    }
}

function Initialize-ProjectIdentity([string]$Root, [string]$Infrastructure, [string]$Id, [string]$DefinitionId, [string]$DefinitionRoot) {
    $folder = Get-ActivationPath (Join-Path $Root '.governance')
    $path = Join-Path $folder 'profile.json'
    $previous = Read-ProjectIdentity $Root $Infrastructure $Id
    $profiles = Get-ActivationPath (Join-Path $Infrastructure 'profiles')
    $builtin = !$DefinitionId -or $DefinitionId -cin 'local-project','managed-project'
    if ($DefinitionId -and $DefinitionId -cnotmatch '^[a-z0-9][a-z0-9-]*$') { throw 'Invalid project profile ID.' }
    $key = if (!$builtin) { $DefinitionId } elseif ($previous) { $previous.profileId } else {
        if ($Id -cmatch '^[a-z0-9][a-z0-9-]*$' -and $Id -cnotin 'local-project','managed-project') { $Id }
        else { 'project-' + [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($Id)).ToLowerInvariant() }
    }
    $dest = Get-ActivationPath (Join-Path $profiles $key)
    Protect-ActivationFiles $folder @($path) -SingleFile
    if (!(Test-Path -LiteralPath $dest)) {
        if ($previous -and $previous.profileId -ceq $key) { throw "The registered profile '$dest' is missing." }
        $template = if ($DefinitionId) { $DefinitionId } else { 'managed-project' }
        $source = if ($DefinitionRoot -and $DefinitionId) { $DefinitionRoot } else { $profiles }
        Copy-VoidAgentProjectDefinition -Source (Join-Path $source $template) -Destination $dest -TemplateId $template -ProfileId $key -DisplayName ([IO.Path]::GetFileName($Root))
    }
    if ((Read-ActivationMap (Join-Path $dest 'profile.json'))['id'] -cne $key) { throw "Profile ID mismatch at '$dest'." }
    if ($previous -and $previous.profileId -ceq $key) { return }
    $identity = [ordered]@{schemaVersion=1; id=$Id; profileId=$key; infrastructureRoot=$Infrastructure}
    Write-VoidAgentJsonFile -Path $path -Value $identity | Out-Null
}
