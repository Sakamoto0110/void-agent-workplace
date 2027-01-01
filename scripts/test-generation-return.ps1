# Offline preflight for a complete 0.17 -> 0.16 return. Never change either tree.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceRoot,
    [Parameter(Mandatory)][string]$ReturnRoot,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$RecoveredDatabaseSha256
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../src/VoidAgent.Filesystem/Storage.ps1')

function Read-Record([string]$File) {
    Assert-PlainGenerationPath $File
    Get-Content -LiteralPath $File -Raw | ConvertFrom-Json -AsHashtable -Depth 64
}

function Read-Layout([string]$Root, [bool]$Legacy) {
    $version = (Read-Record (Join-Path $Root 'version.json')).version
    $expected = if ($Legacy) { '0.16.0.0' } else { '0.17.0.0' }
    if ($version -cne $expected) { throw "Expected VAW $expected." }
    $registry = Get-VawStateDirectory $Root Registry
    $selection = Get-VawStateDirectory $Root Selection
    if ($Legacy -and ((Split-Path $registry -Leaf) -ne '.local' -or (Split-Path $selection -Leaf) -ne '.local')) {
        throw 'The prior reader needs both original state locations.'
    }
    $pointer = Read-Record (Join-Path $selection 'installation.json')
    $index = Read-Record (Join-Path $registry 'activations.json')
    if ($pointer.schemaVersion -ne 1 -or $index.schemaVersion -ne 1 -or !$index.activations.Count) {
        throw 'Invalid installation selection or empty registry.'
    }
    $active = [IO.Path]::GetFullPath($pointer.activationPath,$Root)
    $owner = $null
    $rows = [ordered]@{}
    foreach ($id in ($index.activations.Keys | Sort-Object)) {
        $entry = $index.activations[$id]
        if ($entry['deleted'] -or $entry['deletionId']) { throw 'Resolve incomplete lifecycle changes before return.' }
        if ($entry['memberPolicies'] -or @($entry['ownerPolicy'] | Where-Object { $_ -like 'hide/*' }).Count) {
            throw 'Reconcile policies unsupported by the previous reader before rollback.'
        }
        $file = $entry.activationPath
        $locator = Read-Record $file
        $workspace = $entry.type -ceq 'workspace'
        $path = if ($workspace) { $locator.workplacePath } else { $locator.projectPath }
        $state = Get-VawProjectState $path
        if ($locator.infrastructureRoot -ne $Root -or (Join-Path $state 'activation.json') -ne $file -or
            ($Legacy -and (Split-Path $state -Leaf) -ne '.local') -or
            ($locator['id'] -and $locator.id -cne $id) -or $entry.type -cnotin 'project','workspace') {
            throw "Incomplete locator or different owner for '$id'."
        }
        if ($file -eq $active) {
            if (!$workspace -or !$locator['packages'] -or $owner) { throw 'Invalid selected package owner.' }
            $owner=$id
        }
        $row = [ordered]@{type=$entry.type; name=(Split-Path $path -Leaf); workspace=$entry['workspaceId']
            paused=[bool]$entry['paused']; disabled=[bool]$entry['skillsDisabled']
            rules=@($entry['ownerPolicy'] | Where-Object { $_ } | Sort-Object)}
        if ($workspace) {
            $null = Test-VawGenerationInventory $Root $locator -Full
            $row.inventory = $locator.packageInventorySha256
            $row.revision = $locator.workplaceRevision
            $row.profile = $locator.profileRevision
        } else {
            $identity = Read-Record (Join-Path $path '.governance/profile.json')
            if ($identity.id -cne $id -or $identity.infrastructureRoot -ne $Root) { throw "Project identity mismatch for '$id'." }
            $row.profile = $identity.profileId
            if (Test-Path -LiteralPath (Join-Path $state 'project-setup.json')) {
                $row.adapters = (Test-VawStandaloneGeneration $path).count
                $receipt = Read-Record (Join-Path $state 'project-setup.json')
                $row.profileRevision = $receipt.profileRevision
                $row.files = [ordered]@{}
                foreach ($role in ($receipt.adapters.Keys | Sort-Object)) {
                    $folder = $receipt.adapters[$role].destinationRoot
                    foreach ($item in (Get-ChildItem -LiteralPath $folder -Recurse -Force | Sort-Object FullName)) {
                        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked standalone package item.' }
                        if ($item.PSIsContainer) { continue }
                        $key = "$role/" + [IO.Path]::GetRelativePath($folder,$item.FullName)
                        $row.files.Add($key,(Get-FileHash -LiteralPath $item.FullName).Hash)
                    }
                }
            }
        }
        $rows[$id]=$row
    }
    if (!$owner) { throw 'The selector has no registered owner.' }
    $holds = foreach ($name in 'workspace-deployment','worktree-closure','worktree-closure-legacy-acls.json') {
        $file = Join-Path $Root "policies/frozen-capabilities/$name"
        Assert-PlainGenerationPath $file
        (Get-FileHash -LiteralPath $file).Hash
    }
    return [ordered]@{owner=$owner; registrations=$rows; protections=$holds}
}

try {
    $source = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($SourceRoot))
    $target = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($ReturnRoot))
    if ($source -eq $target) { throw 'Use a separate, inactive return directory.' }
    $mode = Get-VawGenerationContext $source
    if (!$mode.inspectionOnly -or $mode.hostVersion -cne '0.17.0.0' -or $mode.selectedVersion -cne '0.16.0.0') {
        throw 'Expected a 0.17 host inspecting a 0.16 selection.'
    }
    $db = Join-Path $target '.local/setup-bridge/bridge.sqlite'
    Assert-PlainGenerationPath $db
    foreach ($suffix in '','-wal','-shm','-journal') {
        if ((Test-Path -LiteralPath (Join-Path $target "mcp/bridge.sqlite$suffix")) -or
            ($suffix -and (Test-Path -LiteralPath "$db$suffix"))) { throw 'Ambiguous or open return database.' }
    }
    if ((Get-FileHash -LiteralPath $db).Hash -ine $RecoveredDatabaseSha256) { throw 'The return database differs from the recovered snapshot.' }
    $expected = Read-Layout $source $false
    $observed = Read-Layout $target $true
    if (($expected | ConvertTo-Json -Depth 12 -Compress) -cne ($observed | ConvertTo-Json -Depth 12 -Compress)) {
        throw 'Return would change the selection, registration, policy, protection or inventory.'
    }
    @{status='layout_verified'; registrations=$observed.registrations.Count; owner=$observed.owner; switched=$false} | ConvertTo-Json
} catch {
    @{status='blocked';message=$_.Exception.Message;switched=$false} | ConvertTo-Json
    exit 1
}
