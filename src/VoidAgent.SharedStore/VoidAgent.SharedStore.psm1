Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Versioning\VoidAgent.Versioning.psm1') -Force

$script:ContractId = 'void.validation-workspace/1'
$script:InfrastructureRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$script:EntrySchema = Join-Path $script:InfrastructureRoot 'schemas\platform\shared-store-entry.schema.json'
$script:AttemptSchema = Join-Path $script:InfrastructureRoot 'schemas\platform\shared-store-attempt.schema.json'
$script:KeyPattern = '^[a-z0-9][a-z0-9-]*:[A-Za-z0-9][A-Za-z0-9._+-]*$'
$script:AttemptIdPattern = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
# Below this size a hard link saves nothing worth its link-count budget (NTFS allows 1023 per file).
$script:LinkThresholdBytes = 64KB
$script:ErrorNotSameDevice = 17
$script:ErrorTooManyLinks = 1142

if ($IsWindows -and -not ('VoidAgent.NativeHardLink' -as [type])) {
    Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
namespace VoidAgent {
    public static class NativeHardLink {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CreateHardLinkW(string link, string existing, System.IntPtr reserved);
        public static int Create(string link, string existing) {
            return CreateHardLinkW(link, existing, System.IntPtr.Zero) ? 0 : Marshal.GetLastWin32Error();
        }
    }
}
'@
}
if ($IsWindows -and -not ('VoidAgent.NativeFileIdentity' -as [type])) {
    Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace VoidAgent {
    public static class NativeFileIdentity {
        private const int FileIdInfo = 18;
        private const int FileIdInfoSize = 24;
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle handle, int infoClass, byte[] info, uint size);
        // Volume serial and 128-bit file ID: stable across links, and unique on ReFS as well as NTFS.
        public static string Get(SafeFileHandle handle) {
            byte[] info = new byte[FileIdInfoSize];
            return GetFileInformationByHandleEx(handle, FileIdInfo, info, FileIdInfoSize) ? System.Convert.ToHexString(info) : null;
        }
    }
}
'@
}

function ConvertTo-ExtendedPath {
    param([string]$Path)
    # Validation folders nest deeply; CreateHardLinkW needs the extended form past MAX_PATH.
    if ($Path -match '^[A-Za-z]:\\') { return '\\?\' + $Path }
    return $Path
}

function New-HardLink {
    # Returns 0 on success or the platform error; link creation failures are decided by the caller.
    param([string]$Link, [string]$Existing)
    if ($IsWindows) {
        return [VoidAgent.NativeHardLink]::Create((ConvertTo-ExtendedPath $Link), (ConvertTo-ExtendedPath $Existing))
    }
    & ln -- $Existing $Link 2>$null
    return $(if ($LASTEXITCODE -eq 0) { 0 } else { 1 })
}

function Assert-LinkCreated {
    param([int]$Code, [string]$Link, [string]$Existing)
    if ($Code -eq 0) { return }
    if ($Code -eq $script:ErrorNotSameDevice) {
        throw "The shared store and '$Link' are on different volumes. Select a store on the destination volume; the contract forbids a silent copy."
    }
    throw "Could not link '$Link' to '$Existing' (platform error $Code)."
}

function Get-FileIdentity {
    # Returns null when the identity cannot be read; callers must treat that as "not proven the same".
    param([string]$Path)
    try {
        $handle = [IO.File]::OpenHandle($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    }
    catch [IO.IOException], [UnauthorizedAccessException] { return $null }
    try { return [VoidAgent.NativeFileIdentity]::Get($handle) }
    finally { $handle.Dispose() }
}

function Test-LinkToBlob {
    # Only Windows clears the shared attribute on a force delete, so only it needs the identity.
    param([string]$Path, [string]$Blob)
    if (-not $IsWindows) { return $false }
    $identity = Get-FileIdentity $Path
    return ($null -ne $identity -and $identity -ceq (Get-FileIdentity $Blob))
}

function Set-ReadOnly {
    param([string]$Path, [bool]$Value = $true)
    $info = [IO.FileInfo]::new($Path)
    $info.Refresh()
    if ($info.IsReadOnly -ne $Value) { $info.IsReadOnly = $Value }
}

function Resolve-StoreRoot {
    param([string]$StoreRoot)
    if ($StoreRoot) { return [IO.Path]::GetFullPath($StoreRoot).TrimEnd('\', '/') }
    return (Join-Path (Get-VoidAgentDataRoot) 'shared-store')
}

function Get-BlobPath {
    param([string]$Store, [string]$Sha256)
    return (Join-Path (Join-Path (Join-Path $Store 'blobs') $Sha256.Substring(0, 2)) $Sha256)
}

function Get-KeyFileName {
    param([string]$Key)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Key)
    return ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() + '.json')
}

function Get-EntryPath {
    param([string]$Store, [string]$Key)
    if ($Key -cnotmatch $script:KeyPattern) { throw "Invalid shared entry key '$Key'." }
    return (Join-Path (Join-Path $Store 'entries') (Get-KeyFileName $Key))
}

function Get-ContentId {
    param($Files, $EmptyDirectories)
    $builder = [Text.StringBuilder]::new()
    foreach ($file in $Files) { [void]$builder.Append("f`t$($file.path)`t$($file.sha256)`t$($file.length)`n") }
    foreach ($directory in $EmptyDirectories) { [void]$builder.Append("d`t$directory`n") }
    $bytes = [Text.Encoding]::UTF8.GetBytes($builder.ToString())
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Get-TreeInventory {
    # Walks without following reparse points. A folder holding a .git entry is a live checkout.
    param([string]$Root)
    $files = [Collections.Generic.List[IO.FileInfo]]::new()
    $emptyDirectories = [Collections.Generic.List[string]]::new()
    $reparsePoints = [Collections.Generic.List[string]]::new()
    $checkouts = [Collections.Generic.List[string]]::new()
    $pending = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $pending.Push([IO.DirectoryInfo]::new($Root))
    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        $children = @($directory.EnumerateFileSystemInfos())
        if (@($children | Where-Object { $_.Name -ceq '.git' }).Count -gt 0) {
            $checkouts.Add($directory.FullName)
            continue
        }
        if ($children.Count -eq 0 -and $directory.FullName.TrimEnd('\', '/') -ne $Root.TrimEnd('\', '/')) {
            $emptyDirectories.Add($directory.FullName)
        }
        foreach ($child in $children) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { $reparsePoints.Add($child.FullName) }
            elseif ($child -is [IO.DirectoryInfo]) { $pending.Push($child) }
            else { $files.Add($child) }
        }
    }
    return [pscustomobject]@{
        Files = $files; EmptyDirectories = $emptyDirectories
        ReparsePoints = $reparsePoints; Checkouts = $checkouts
    }
}

function Get-RelativeManifestPath {
    param([string]$Root, [string]$FullName)
    $relative = [IO.Path]::GetRelativePath($Root, $FullName).Replace('\', '/')
    if (-not (Test-VoidAgentRelativePath -Path $relative -AllowWildcards)) {
        throw "Path '$relative' cannot be recorded in a shared entry."
    }
    return $relative
}

function Join-ManifestPath {
    param([string]$Root, [string]$Relative)
    if (-not (Test-VoidAgentRelativePath -Path $Relative -AllowWildcards)) {
        throw "Shared entry contains the unsafe path '$Relative'."
    }
    return [IO.Path]::GetFullPath([IO.Path]::Combine($Root, $Relative.Replace('/', [IO.Path]::DirectorySeparatorChar)))
}

function Assert-SeparatePaths {
    param([string]$Store, [string]$Path)
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $separator = [IO.Path]::DirectorySeparatorChar
    if (($Path + $separator).StartsWith($Store + $separator, $comparison) -or
        ($Store + $separator).StartsWith($Path + $separator, $comparison)) {
        throw "'$Path' and the shared store '$Store' must not contain each other."
    }
}

function Add-BlobFromCopy {
    # Copies through a temporary name so a blob is only ever visible complete.
    param([string]$Store, [string]$Source, [string]$Sha256)
    $blob = Get-BlobPath $Store $Sha256
    if (Test-Path -LiteralPath $blob -PathType Leaf) { return }
    $temporaryRoot = Join-Path $Store 'tmp'
    [void][IO.Directory]::CreateDirectory($temporaryRoot)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $blob))
    $temporary = Join-Path $temporaryRoot ([Guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::Copy($Source, $temporary)
        if ((Get-VoidAgentFileHash -Path $temporary) -cne $Sha256) {
            throw "'$Source' changed while it was being imported."
        }
        Set-ReadOnly $temporary
        try { [IO.File]::Move($temporary, $blob) }
        catch [IO.IOException] { if (-not (Test-Path -LiteralPath $blob -PathType Leaf)) { throw } }
    }
    finally {
        if (Test-Path -LiteralPath $temporary) {
            Set-ReadOnly $temporary $false
            Remove-Item -LiteralPath $temporary -Force
        }
    }
}

function Read-Entry {
    param([string]$Store, [string]$Key)
    $path = Get-EntryPath $Store $Key
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    Assert-VoidAgentJsonDocument -Path $path -SchemaPath $script:EntrySchema | Out-Null
    $entry = (Read-VoidAgentJsonFile -Path $path).Value
    if ([string]$entry.key -cne $Key) { throw "Shared entry '$path' does not belong to key '$Key'." }
    $actual = Get-ContentId @($entry.files) @($entry.emptyDirectories)
    if ($actual -cne [string]$entry.contentId) {
        throw "Shared entry '$Key' does not match its content identity."
    }
    return $entry
}

function ConvertTo-EntrySummary {
    param($Entry, [bool]$Reused)
    return [pscustomobject]@{
        found = $true
        reused = $Reused
        key = [string]$Entry.key
        kind = [string]$Entry.kind
        contentId = [string]$Entry.contentId
        description = [string]$Entry.description
        fileCount = [long]$Entry.fileCount
        totalBytes = [long]$Entry.totalBytes
        evidenceReference = "shared-entry:$($Entry.contentId)"
    }
}

function Add-AttemptUse {
    param([string]$Store, [string]$AttemptId, [string]$Operation, [string]$Path, [string]$ContentId)
    $ledgerPath = Join-Path (Join-Path $Store 'attempts') "$AttemptId.json"
    $now = [DateTimeOffset]::UtcNow.ToString('o')
    $uses = @()
    if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) {
        Assert-VoidAgentJsonDocument -Path $ledgerPath -SchemaPath $script:AttemptSchema | Out-Null
        $uses = @((Read-VoidAgentJsonFile -Path $ledgerPath).Value.uses)
    }
    $uses += [pscustomobject]@{
        operation = $Operation; path = $Path
        contentId = $(if ($ContentId) { $ContentId } else { $null }); recordedAt = $now
    }
    Write-VoidAgentJsonFile -Path $ledgerPath -WhatIf:$false -Value ([ordered]@{
        schemaVersion = 1; contractId = $script:ContractId; attemptId = $AttemptId
        updatedAt = $now; uses = @($uses)
    }) | Out-Null
    Assert-VoidAgentJsonDocument -Path $ledgerPath -SchemaPath $script:AttemptSchema | Out-Null
}

function Assert-AttemptId {
    param([string]$AttemptId)
    if ($AttemptId -cnotmatch $script:AttemptIdPattern) { throw "Invalid attempt ID '$AttemptId'." }
}

function Get-VoidAgentSharedEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Key, [string]$StoreRoot)
    $store = Resolve-StoreRoot $StoreRoot
    $entry = Read-Entry $store $Key
    if ($null -eq $entry) { return [pscustomobject]@{ found = $false; key = $Key; storeRoot = $store } }
    return ConvertTo-EntrySummary $entry $true
}

function Import-VoidAgentSharedTree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][ValidateSet('source-snapshot', 'tool', 'package', 'build-output', 'fixture')][string]$Kind,
        [Parameter(Mandatory = $true)][string]$Description,
        [string]$Key,
        [string]$StoreRoot
    )
    $ErrorActionPreference = 'Stop'
    $store = Resolve-StoreRoot $StoreRoot
    $source = [IO.Path]::GetFullPath($SourcePath).TrimEnd('\', '/')
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { throw "Import source '$source' is not a directory." }
    Assert-SeparatePaths $store $source
    return Add-SealedTree -Store $store -Source $source -Kind $Kind -Description $Description -Key $Key
}

function Add-SealedTree {
    param([string]$Store, [string]$Source, [string]$Kind, [string]$Description, [string]$Key)
    $store = $Store
    $source = $Source
    $inventory = Get-TreeInventory $source
    if ($inventory.ReparsePoints.Count -gt 0) {
        throw "Import source contains reparse points, which cannot be sealed: '$($inventory.ReparsePoints[0])'."
    }
    if ($inventory.Checkouts.Count -gt 0) {
        throw "Import source contains a Git checkout at '$($inventory.Checkouts[0])'. Snapshot the commit instead."
    }

    $files = @(foreach ($file in $inventory.Files) {
        [pscustomobject]@{
            path = Get-RelativeManifestPath $source $file.FullName
            sha256 = Get-VoidAgentFileHash -Path $file.FullName
            length = [long]$file.Length
            source = $file.FullName
        }
    })
    $sortKeys = [string[]]@(foreach ($file in $files) { $file.path })
    [Array]::Sort($sortKeys, $files, [StringComparer]::Ordinal)
    $emptyDirectories = [string[]]@($inventory.EmptyDirectories | ForEach-Object { Get-RelativeManifestPath $source $_ })
    [Array]::Sort($emptyDirectories, [StringComparer]::Ordinal)
    $contentId = Get-ContentId $files $emptyDirectories
    if (-not $Key) { $Key = "content:$contentId" }

    $existing = Read-Entry $store $Key
    if ($null -ne $existing) {
        if ([string]$existing.contentId -cne $contentId) {
            throw "Key '$Key' is sealed with different content ($($existing.contentId)). One key names one content; this import has $contentId."
        }
        return ConvertTo-EntrySummary $existing $true
    }

    foreach ($file in $files) { Add-BlobFromCopy $store $file.source $file.sha256 }
    $document = [ordered]@{
        schemaVersion = 1
        contractId = $script:ContractId
        key = $Key
        kind = $Kind
        contentId = $contentId
        description = $Description
        createdAt = [DateTimeOffset]::UtcNow.ToString('o')
        platformVersion = [string](Read-VoidAgentVersion -Path (Join-Path $script:InfrastructureRoot 'version.json') `
            -SchemaPath (Join-Path $script:InfrastructureRoot 'schemas\platform\version.schema.json')).version
        fileCount = [long]$files.Count
        totalBytes = [long](($files | Measure-Object -Property length -Sum).Sum)
        files = @($files | ForEach-Object { [ordered]@{ path = $_.path; sha256 = $_.sha256; length = $_.length } })
        emptyDirectories = @($emptyDirectories)
    }
    $entryPath = Get-EntryPath $store $Key
    Write-VoidAgentJsonFile -Path $entryPath -Value $document -WhatIf:$false | Out-Null
    return ConvertTo-EntrySummary (Read-Entry $store $Key) $false
}

function Save-VoidAgentGitSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RepositoryPath,
        [string]$Revision = 'HEAD',
        [string]$StoreRoot
    )
    $ErrorActionPreference = 'Stop'
    $store = Resolve-StoreRoot $StoreRoot
    $repository = [IO.Path]::GetFullPath($RepositoryPath)
    $commit = (& git -C $repository rev-parse --verify --quiet "$Revision^{commit}")
    if ($LASTEXITCODE -ne 0 -or -not $commit) { throw "Revision '$Revision' is not a commit in '$repository'." }
    $tree = (& git -C $repository rev-parse --verify "$commit^{tree}")
    if ($LASTEXITCODE -ne 0) { throw "Could not resolve the tree of commit '$commit'." }

    $key = "git-tree:$tree"
    $existing = Read-Entry $store $key
    if ($null -ne $existing) { return ConvertTo-EntrySummary $existing $true }

    $listing = @(& git -C $repository ls-tree -r $tree)
    if ($LASTEXITCODE -ne 0) { throw "Could not list tree '$tree'." }
    $unsupported = @($listing | Where-Object { $_ -match '^(160000|120000) ' })
    if ($unsupported.Count -gt 0) {
        throw "Tree '$tree' contains submodules or symbolic links, which a snapshot cannot seal: $($unsupported[0])"
    }

    # A private index materializes the tree without touching the repository's index, HEAD,
    # or worktree list, so a frozen repository stays exactly as it was.
    $temporaryRoot = Join-Path $store 'tmp'
    [void][IO.Directory]::CreateDirectory($temporaryRoot)
    $work = Join-Path $temporaryRoot ([Guid]::NewGuid().ToString('N'))
    $previousIndex = $env:GIT_INDEX_FILE
    try {
        [void][IO.Directory]::CreateDirectory($work)
        $env:GIT_INDEX_FILE = "$work.index"
        & git -C $repository read-tree $tree
        if ($LASTEXITCODE -ne 0) { throw "git read-tree failed for '$tree'." }
        & git -C $repository checkout-index --all --force "--prefix=$($work.Replace('\', '/'))/"
        if ($LASTEXITCODE -ne 0) { throw "git checkout-index failed for '$tree'." }
        $env:GIT_INDEX_FILE = $previousIndex
        return Add-SealedTree -Store $store -Source $work -Kind 'source-snapshot' `
            -Description "Git commit $commit" -Key $key
    }
    finally {
        $env:GIT_INDEX_FILE = $previousIndex
        foreach ($leftover in @($work, "$work.index", "$work.index.lock")) {
            if (Test-Path -LiteralPath $leftover) { Remove-Item -LiteralPath $leftover -Recurse -Force }
        }
    }
}

function Test-VoidAgentSharedEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [string]$ViewPath,
        [string]$StoreRoot
    )
    $ErrorActionPreference = 'Stop'
    $store = Resolve-StoreRoot $StoreRoot
    $entry = Read-Entry $store $Key
    if ($null -eq $entry) { throw "Shared entry '$Key' does not exist in '$store'." }

    $missing = [Collections.Generic.List[string]]::new()
    $modified = [Collections.Generic.List[string]]::new()
    $view = if ($ViewPath) { [IO.Path]::GetFullPath($ViewPath) } else { $null }
    foreach ($file in @($entry.files)) {
        $target = if ($view) { Join-ManifestPath $view ([string]$file.path) } else { Get-BlobPath $store ([string]$file.sha256) }
        if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { $missing.Add([string]$file.path); continue }
        $info = [IO.FileInfo]::new($target)
        $info.Refresh()
        if ($info.Length -ne [long]$file.length -or (Get-VoidAgentFileHash -Path $target) -cne [string]$file.sha256) {
            $modified.Add([string]$file.path)
        }
        elseif (-not $view) {
            # Force-deleting another link clears the shared attribute; bytes were just confirmed.
            Set-ReadOnly $target
        }
    }
    return [pscustomobject]@{
        valid = ($missing.Count -eq 0 -and $modified.Count -eq 0)
        key = $Key
        contentId = [string]$entry.contentId
        scope = $(if ($view) { 'view' } else { 'store' })
        path = $(if ($view) { $view } else { $store })
        checkedFiles = @($entry.files).Count
        missing = @($missing)
        modified = @($modified)
        evidenceReference = "shared-entry:$($entry.contentId)"
    }
}

function Mount-VoidAgentSharedEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$AttemptId,
        [string]$StoreRoot
    )
    $ErrorActionPreference = 'Stop'
    Assert-AttemptId $AttemptId
    $store = Resolve-StoreRoot $StoreRoot
    $target = [IO.Path]::GetFullPath($Destination).TrimEnd('\', '/')
    Assert-SeparatePaths $store $target
    if (Test-Path -LiteralPath $target) { throw "Mount destination '$target' already exists." }

    $verification = Test-VoidAgentSharedEntry -Key $Key -StoreRoot $store
    if (-not $verification.valid) {
        throw "Shared entry '$Key' failed verification (missing: $($verification.missing.Count), modified: $($verification.modified.Count)). It is reported, not repaired."
    }
    $entry = Read-Entry $store $Key

    $stage = "$target.vaw-mounting-$([Guid]::NewGuid().ToString('N'))"
    $linked = 0L; $copied = 0L; $sharedBytes = 0L
    try {
        [void][IO.Directory]::CreateDirectory($stage)
        foreach ($directory in @($entry.emptyDirectories)) {
            [void][IO.Directory]::CreateDirectory((Join-ManifestPath $stage ([string]$directory)))
        }
        foreach ($file in @($entry.files)) {
            $path = Join-ManifestPath $stage ([string]$file.path)
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
            $blob = Get-BlobPath $store ([string]$file.sha256)
            $code = -1
            if ([long]$file.length -ge $script:LinkThresholdBytes) {
                $code = New-HardLink -Link $path -Existing $blob
                if ($code -ne 0 -and $code -ne $script:ErrorTooManyLinks) { Assert-LinkCreated $code $path $blob }
            }
            if ($code -eq 0) { $linked++; $sharedBytes += [long]$file.length }
            else {
                [IO.File]::Copy($blob, $path)
                Set-ReadOnly $path
                $copied++
            }
        }
        [IO.Directory]::Move($stage, $target)
    }
    catch {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
        # Removing links cleared the shared read-only attribute; restore it before reporting.
        foreach ($file in @($entry.files)) { Set-ReadOnly (Get-BlobPath $store ([string]$file.sha256)) }
        throw
    }
    Add-AttemptUse $store $AttemptId 'mount' $target ([string]$entry.contentId)
    return [pscustomobject]@{
        status = 'mounted'
        key = $Key
        contentId = [string]$entry.contentId
        destination = $target
        attemptId = $AttemptId
        linkedFiles = $linked
        copiedFiles = $copied
        sharedBytes = $sharedBytes
        evidenceReference = "shared-entry:$($entry.contentId)"
    }
}

function Unlock-VoidAgentSharedFile {
    # Replaces one link with a private writable copy so an attempt can change that file only.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [string]$StoreRoot)
    $ErrorActionPreference = 'Stop'
    $store = Resolve-StoreRoot $StoreRoot
    $resolved = [IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) { throw "File '$resolved' does not exist." }
    $sha256 = Get-VoidAgentFileHash -Path $resolved
    $blob = Get-BlobPath $store $sha256
    $temporary = "$resolved.vaw-unlock-$([Guid]::NewGuid().ToString('N'))"
    try {
        [IO.File]::Copy($resolved, $temporary)
        Set-ReadOnly $temporary $false
        Set-ReadOnly $resolved $false
        [IO.File]::Move($temporary, $resolved, $true)
    }
    finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
        if (Test-Path -LiteralPath $blob -PathType Leaf) { Set-ReadOnly $blob }
    }
    return [pscustomobject]@{ status = 'unlocked'; path = $resolved; previousSha256 = $sha256 }
}

function Register-VoidAgentSharedBuildTree {
    # Records a build tree before its first output, so cleanup can match it to its attempt.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$AttemptId,
        [string]$StoreRoot
    )
    $ErrorActionPreference = 'Stop'
    Assert-AttemptId $AttemptId
    $store = Resolve-StoreRoot $StoreRoot
    $target = [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    if ([IO.Path]::GetPathRoot($target).TrimEnd('\', '/') -eq $target) { throw "A volume root cannot be a build tree." }
    Assert-SeparatePaths $store $target
    if (Test-Path -LiteralPath $target -PathType Leaf) { throw "'$target' is a file, not a build tree." }

    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $ledgerPath = Join-Path (Join-Path $store 'attempts') "$AttemptId.json"
    if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) {
        Assert-VoidAgentJsonDocument -Path $ledgerPath -SchemaPath $script:AttemptSchema | Out-Null
        foreach ($use in @((Read-VoidAgentJsonFile -Path $ledgerPath).Value.uses)) {
            if ([string]$use.operation -ceq 'build' -and ([string]$use.path).Equals($target, $comparison)) {
                return [pscustomobject]@{ status = 'already_registered'; path = $target; attemptId = $AttemptId }
            }
        }
    }
    Add-AttemptUse $store $AttemptId 'build' $target $null
    return [pscustomobject]@{ status = 'registered'; path = $target; attemptId = $AttemptId }
}

function Invoke-VoidAgentSharedAdoption {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$AttemptPath,
        [Parameter(Mandatory = $true)][string]$AttemptId,
        [long]$MinimumBytes = 1MB,
        [string]$StoreRoot
    )
    $ErrorActionPreference = 'Stop'
    Assert-AttemptId $AttemptId
    if ($MinimumBytes -lt 1) { throw 'MinimumBytes must be positive.' }
    $store = Resolve-StoreRoot $StoreRoot
    $root = [IO.Path]::GetFullPath($AttemptPath).TrimEnd('\', '/')
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "Attempt folder '$root' is not a directory." }
    Assert-SeparatePaths $store $root
    # Read the preference directly: ShouldProcess would print into the command's JSON output.
    $dryRun = [bool]$WhatIfPreference

    $inventory = Get-TreeInventory $root
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $trustedBlobs = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $candidates = 0L; $newBlobs = 0L; $linked = 0L; $alreadyShared = 0L
    $reclaimedBytes = 0L; $changed = 0L; $inUse = 0L; $linkLimit = 0L

    foreach ($file in $inventory.Files) {
        $file.Refresh()
        if ($file.Length -lt $MinimumBytes) { continue }
        $candidates++
        $length = $file.Length
        $writeTime = $file.LastWriteTimeUtc
        try { $sha256 = Get-VoidAgentFileHash -Path $file.FullName }
        catch { $inUse++; continue }
        $file.Refresh()
        if ($file.Length -ne $length -or $file.LastWriteTimeUtc -ne $writeTime) { $changed++; continue }

        $blob = Get-BlobPath $store $sha256
        $blobExists = Test-Path -LiteralPath $blob -PathType Leaf
        # Read-only alone cannot prove a link: force-deleting any sibling clears the shared attribute.
        $isBlobLink = $blobExists -and (Test-LinkToBlob $file.FullName $blob)
        if ($isBlobLink -or ($file.IsReadOnly -and (Get-Item -LiteralPath $file.FullName -Force).LinkType -ceq 'HardLink')) {
            if ($isBlobLink -and -not $dryRun) { Set-ReadOnly $blob }
            $alreadyShared++
            continue
        }
        if ($dryRun) {
            if ($blobExists -or -not $seen.Add($sha256)) { $reclaimedBytes += $length }
            continue
        }

        if (-not $blobExists) {
            # The first copy becomes the blob by linking, so no bytes are duplicated to store it.
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $blob))
            Assert-LinkCreated (New-HardLink -Link $blob -Existing $file.FullName) $blob $file.FullName
            Set-ReadOnly $blob
            [void]$trustedBlobs.Add($sha256)
            $newBlobs++
            continue
        }

        # Never trade good bytes for a damaged blob: confirm a stored blob once per run before use.
        if (-not $trustedBlobs.Contains($sha256)) {
            if ((Get-VoidAgentFileHash -Path $blob) -cne $sha256) {
                throw "Blob '$blob' does not match its identity. Adoption stopped; nothing further was replaced."
            }
            [void]$trustedBlobs.Add($sha256)
        }
        $temporary = "$($file.FullName).vaw-link-$([Guid]::NewGuid().ToString('N'))"
        $code = New-HardLink -Link $temporary -Existing $blob
        if ($code -eq $script:ErrorTooManyLinks) { $linkLimit++; continue }
        Assert-LinkCreated $code $temporary $blob
        $wasReadOnly = $file.IsReadOnly
        try {
            if ($wasReadOnly) { Set-ReadOnly $file.FullName $false }
            [IO.File]::Move($temporary, $file.FullName, $true)
            $linked++
            $reclaimedBytes += $length
        }
        catch [IO.IOException], [UnauthorizedAccessException] {
            $inUse++
            if ($wasReadOnly) { Set-ReadOnly $file.FullName }
        }
        finally {
            if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
            Set-ReadOnly $blob
        }
    }

    if (-not $dryRun) { Add-AttemptUse $store $AttemptId 'adopt' $root $null }
    return [pscustomobject]@{
        status = $(if ($dryRun) { 'would_adopt' } else { 'adopted' })
        attemptPath = $root
        attemptId = $AttemptId
        minimumBytes = $MinimumBytes
        candidateFiles = $candidates
        newBlobs = $newBlobs
        linkedFiles = $linked
        alreadyShared = $alreadyShared
        reclaimedBytes = $reclaimedBytes
        skipped = [pscustomobject]@{
            changedWhileReading = $changed
            inUse = $inUse
            linkLimit = $linkLimit
            reparsePoints = $inventory.ReparsePoints.Count
            gitCheckouts = $inventory.Checkouts.Count
        }
    }
}

Export-ModuleMember -Function @(
    'Get-VoidAgentSharedEntry',
    'Import-VoidAgentSharedTree',
    'Invoke-VoidAgentSharedAdoption',
    'Mount-VoidAgentSharedEntry',
    'Register-VoidAgentSharedBuildTree',
    'Save-VoidAgentGitSnapshot',
    'Test-VoidAgentSharedEntry',
    'Unlock-VoidAgentSharedFile'
)
