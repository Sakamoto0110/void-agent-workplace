Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Versioning\VoidAgent.Versioning.psm1') -Force

# Version 1 policies are only planned: that path moves, deletes, and writes nothing.
# Version 2 owner settings still define the authorized roots and holds.
$script:ContractId = 'void.workspace-cleanup/1'
$script:InfrastructureRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$script:PolicySchema = Join-Path $script:InfrastructureRoot 'schemas\platform\cleanup-policy.schema.json'
$script:EntrySchema = Join-Path $script:InfrastructureRoot 'schemas\platform\shared-store-entry.schema.json'
$script:AttemptSchema = Join-Path $script:InfrastructureRoot 'schemas\platform\shared-store-attempt.schema.json'
$script:Ignore = [StringComparison]::OrdinalIgnoreCase
$script:KeyPattern = '^[a-z0-9][a-z0-9-]*:[A-Za-z0-9][A-Za-z0-9._+-]*$'
$script:DefaultThresholds = [ordered]@{
    attemptAgeDays = 14; keepNewestAttempts = 3; quarantineDays = 7; graceHours = 24; planValidityHours = 24
}
$script:ClassOrder = @(
    'store-leftover', 'unused-blob', 'sealed-entry', 'attempt', 'cited-attempt', 'registered-build-tree',
    'build-tree', 'orphan-worktree', 'prunable-worktree-metadata', 'registered-worktree'
)

if ($IsWindows -and -not ('VoidAgent.CleanupNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
namespace VoidAgent {
    public sealed class CleanupFileFacts { public string Identity; public uint Links; }
    public static class CleanupNative {
        [StructLayout(LayoutKind.Sequential)]
        private struct ByHandleFileInformation {
            public uint Attributes;
            public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
            public uint VolumeSerial, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
        }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out ByHandleFileInformation info);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle handle, int infoClass, byte[] info, uint size);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern uint GetFinalPathNameByHandleW(SafeFileHandle handle, StringBuilder path, uint length, uint flags);
        private const uint ReadAttributes = 0x80, ShareAll = 7, OpenExisting = 3;
        private const uint BackupSemantics = 0x02000000, OpenReparsePoint = 0x00200000;
        private static SafeFileHandle Open(string path, bool follow) {
            return CreateFileW(path, ReadAttributes, ShareAll, IntPtr.Zero, OpenExisting, BackupSemantics | (follow ? 0u : OpenReparsePoint), IntPtr.Zero);
        }
        // Volume serial and 128-bit file ID, the identity the shared store uses, plus the link count.
        public static CleanupFileFacts Read(string path) {
            using (SafeFileHandle handle = Open(path, false)) {
                if (handle.IsInvalid) return null;
                ByHandleFileInformation info;
                if (!GetFileInformationByHandle(handle, out info)) return null;
                byte[] id = new byte[24];
                if (!GetFileInformationByHandleEx(handle, 18, id, 24)) return null;
                return new CleanupFileFacts { Identity = Convert.ToHexString(id), Links = info.Links };
            }
        }
        public static string FinalPath(string path) {
            using (SafeFileHandle handle = Open(path, true)) {
                if (handle.IsInvalid) return null;
                StringBuilder buffer = new StringBuilder(1024);
                uint length = GetFinalPathNameByHandleW(handle, buffer, (uint)buffer.Capacity, 0);
                if (length > buffer.Capacity) {
                    buffer = new StringBuilder((int)length + 1);
                    length = GetFinalPathNameByHandleW(handle, buffer, (uint)buffer.Capacity, 0);
                }
                return length == 0 ? null : buffer.ToString();
            }
        }
    }
}
'@
}

function Get-Prop {
    param($Object, [string]$Name, $Default = $null)
    if ($null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    return $Default
}

function ConvertTo-PlanPath {
    param([string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    $root = [IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $root.Length) { $full = $full.TrimEnd('\', '/') }
    return $full
}

function Test-Within {
    # True when Path is Root or lies below it.
    param([string]$Path, [string]$Root)
    if ($Path.Equals($Root, $script:Ignore)) { return $true }
    $prefix = if ($Root.EndsWith('\')) { $Root } else { $Root + '\' }
    return $Path.StartsWith($prefix, $script:Ignore)
}

function Find-Hold {
    param([string]$Path, $Holds)
    foreach ($hold in @($Holds)) { if (Test-Within $Path $hold) { return $hold } }
    return $null
}

function Get-ExtendedPath {
    param([string]$Path)
    if ($Path -match '^[A-Za-z]:\\') { return '\\?\' + $Path }
    if ($Path.StartsWith('\\') -and -not $Path.StartsWith('\\?\')) { return '\\?\UNC\' + $Path.Substring(2) }
    return $Path
}

function Get-Facts {
    param([string]$Path)
    return [VoidAgent.CleanupNative]::Read((Get-ExtendedPath $Path))
}

function Get-FinalPath {
    param([string]$Path)
    $final = [VoidAgent.CleanupNative]::FinalPath((Get-ExtendedPath $Path))
    if (-not $final) { return $null }
    if ($final.StartsWith('\\?\UNC\')) { return '\\' + $final.Substring(8) }
    if ($final.StartsWith('\\?\')) { return $final.Substring(4) }
    return $final
}

function ConvertTo-SearchText {
    param([string]$Text)
    return $Text.Replace('\\', '/').Replace('\', '/').ToLowerInvariant()
}

function Get-RelativeText {
    param([string]$Root, [string]$Path)
    return [IO.Path]::GetRelativePath($Root, $Path).Replace('\', '/')
}

function Invoke-TreeScan {
    # Lists names first and checks holds before reading any attribute, so a held path is never opened.
    param([string]$Path, $Holds)
    $scan = [pscustomobject]@{
        Files = [Collections.Generic.List[IO.FileInfo]]::new()
        DirectoryCount = 0L
        NewestWrite = [DateTime]::MinValue
        GitEntries = [Collections.Generic.List[string]]::new()
        ReparsePoints = [Collections.Generic.List[string]]::new()
        HeldInside = [Collections.Generic.List[string]]::new()
        Errors = [Collections.Generic.List[string]]::new()
    }
    try { $attributes = [IO.File]::GetAttributes($Path) }
    catch { $scan.Errors.Add("${Path}: $($_.Exception.Message)"); return $scan }
    if ($attributes -band [IO.FileAttributes]::ReparsePoint) { $scan.ReparsePoints.Add($Path); return $scan }
    if (-not ($attributes -band [IO.FileAttributes]::Directory)) {
        $single = [IO.FileInfo]::new($Path)
        $scan.Files.Add($single)
        $scan.NewestWrite = $single.LastWriteTimeUtc
        return $scan
    }
    $scan.NewestWrite = [IO.Directory]::GetLastWriteTimeUtc($Path)
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        try { $names = [IO.Directory]::GetFileSystemEntries($directory) }
        catch { $scan.Errors.Add("${directory}: $($_.Exception.Message)"); continue }
        [Array]::Sort($names, [StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in $names) {
            if (Find-Hold $entry $Holds) { $scan.HeldInside.Add($entry); continue }
            if ([IO.Path]::GetFileName($entry) -ieq '.git') { $scan.GitEntries.Add($entry); continue }
            try { $entryAttributes = [IO.File]::GetAttributes($entry) }
            catch { $scan.Errors.Add("${entry}: $($_.Exception.Message)"); continue }
            if ($entryAttributes -band [IO.FileAttributes]::ReparsePoint) { $scan.ReparsePoints.Add($entry); continue }
            if ($entryAttributes -band [IO.FileAttributes]::Directory) {
                $scan.DirectoryCount++
                $written = [IO.Directory]::GetLastWriteTimeUtc($entry)
                if ($written -gt $scan.NewestWrite) { $scan.NewestWrite = $written }
                $pending.Push($entry)
            }
            else {
                $file = [IO.FileInfo]::new($entry)
                $scan.Files.Add($file)
                if ($file.LastWriteTimeUtc -gt $scan.NewestWrite) { $scan.NewestWrite = $file.LastWriteTimeUtc }
            }
        }
    }
    return $scan
}

function New-PlanItem {
    param([string]$Class, [string]$Reach, [string]$Path, [string]$Key, [string]$Project)
    return [pscustomobject]@{
        Class = $Class; Reach = $Reach; Path = $Path; Key = $Key; Project = $Project
        Held = $false
        Reasons = [Collections.Generic.List[string]]::new()
        Details = [Collections.Generic.List[string]]::new()
        AttemptIds = [Collections.Generic.List[string]]::new()
        ListedBy = [Collections.Generic.List[string]]::new()
        Citations = [Collections.Generic.List[string]]::new()
        Scan = $null; Report = $null
        ReclaimableBytes = 0L; UnknownIdentities = 0L
    }
}

function Add-Reason {
    param($Item, [string]$Code, [string]$Detail)
    if (-not $Item.Reasons.Contains($Code)) { $Item.Reasons.Add($Code) }
    if ($Detail -and $Item.Details.Count -lt 20) { $Item.Details.Add("${Code}: $Detail") }
}

function Get-Verdict {
    param($Item)
    if ($Item.Held) { return 'held' }
    if ($Item.Reasons.Count -gt 0) { return 'blocked' }
    if ($Item.Reach -ceq 'automatic') { return 'eligible' }
    if ($Item.Reach -ceq 'report-only') { return 'report-only' }
    return 'named'
}

function Test-Removable {
    param($Item)
    $verdict = Get-Verdict $Item
    return ($verdict -ceq 'eligible' -or $verdict -ceq 'named')
}

function Add-ScanReasons {
    param($Item, [switch]$AllowRootGit)
    $scan = $Item.Scan
    foreach ($problem in $scan.Errors) { Add-Reason $Item 'unreadable' $problem }
    if ($scan.HeldInside.Count -gt 0) { Add-Reason $Item 'contains_held_path' $scan.HeldInside[0] }
    $gitEntries = @($scan.GitEntries | Where-Object {
        -not ($AllowRootGit -and (Split-Path -Parent $_).Equals($Item.Path, $script:Ignore))
    })
    if ($gitEntries.Count -gt 0) { Add-Reason $Item 'contains_git_entry' $gitEntries[0] }
    if ($scan.ReparsePoints.Contains($Item.Path)) { Add-Reason $Item 'reparse_point' $Item.Path }
    elseif ($scan.ReparsePoints.Count -gt 0) { Add-Reason $Item 'contains_reparse_point' $scan.ReparsePoints[0] }
}

function Invoke-QuietGit {
    param([string]$Root, [string[]]$Arguments)
    $output = & git -C $Root @Arguments 2>$null
    return [pscustomobject]@{ Code = $LASTEXITCODE; Output = @($output) }
}

function Get-GitContext {
    param([string]$ProjectRoot)
    $result = Invoke-QuietGit $ProjectRoot @('rev-parse', '--show-toplevel')
    if ($result.Code -ne 0 -or $result.Output.Count -eq 0) { return [pscustomobject]@{ IsRepository = $false; Root = $null } }
    return [pscustomobject]@{ IsRepository = $true; Root = ConvertTo-PlanPath ([string]$result.Output[0]) }
}

function Add-TrackedReason {
    param($Item, $Git, [string]$ProjectRoot)
    if (-not $Git.IsRepository) { return }
    $relative = Get-RelativeText $ProjectRoot $Item.Path
    $result = Invoke-QuietGit $ProjectRoot @('ls-files', '--cached', '--', ":(literal)$relative")
    if ($result.Code -ne 0) { Add-Reason $Item 'git_failed' 'ls-files' }
    elseif (@($result.Output | Where-Object { $_ }).Count -gt 0) { Add-Reason $Item 'tracked_by_git' $result.Output[0] }
}

function Get-EvidenceReferences {
    param($Value)
    if ($null -eq $Value -or $Value -is [string]) { return }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        foreach ($property in $Value.PSObject.Properties) {
            if ($property.Name -ceq 'evidenceReferences') {
                foreach ($reference in @($property.Value)) { if ($reference -is [string]) { $reference } }
            }
            Get-EvidenceReferences $property.Value
        }
        return
    }
    if ($Value -is [Collections.IEnumerable]) { foreach ($element in $Value) { Get-EvidenceReferences $element } }
}

function New-CitationIndex {
    param([string]$Root, [string]$ProjectRoot, $Holds)
    $index = [pscustomobject]@{
        Root = $Root; ProjectRoot = $ProjectRoot; Present = $false
        Documents = [Collections.Generic.List[object]]::new()
        References = [Collections.Generic.List[string]]::new()
        Problems = [Collections.Generic.List[string]]::new()
    }
    if (Find-Hold $Root $Holds) { $index.Problems.Add("held: $Root"); return $index }
    if (-not [IO.Directory]::Exists($Root)) { return $index }
    $index.Present = $true
    $scan = Invoke-TreeScan $Root $Holds
    foreach ($problem in $scan.Errors) { $index.Problems.Add("unreadable: $problem") }
    foreach ($held in $scan.HeldInside) { $index.Problems.Add("held: $held") }
    foreach ($reparse in $scan.ReparsePoints) { $index.Problems.Add("reparse point: $reparse") }
    foreach ($file in $scan.Files) {
        try { $text = [IO.File]::ReadAllText($file.FullName) }
        catch { $index.Problems.Add("unreadable: $($file.FullName)"); continue }
        if ($file.Extension -ieq '.json') {
            try { $value = $text | ConvertFrom-Json -Depth 100 -ErrorAction Stop }
            catch { $index.Problems.Add("invalid document: $($file.FullName)"); continue }
            foreach ($reference in @(Get-EvidenceReferences $value)) { $index.References.Add($reference) }
        }
        $index.Documents.Add([pscustomobject]@{ Path = $file.FullName; Text = ConvertTo-SearchText $text })
    }
    return $index
}

function Resolve-ReferencePath {
    param([string]$Reference, [string]$ProjectRoot)
    if ([string]::IsNullOrWhiteSpace($Reference)) { return $null }
    if ($Reference -match '^[A-Za-z]:[\\/]' -or $Reference.StartsWith('\\')) {
        try { return ConvertTo-PlanPath $Reference } catch { return $null }
    }
    if (-not $ProjectRoot -or $Reference -match '^[A-Za-z][A-Za-z0-9+.-]*:') { return $null }
    $relative = $Reference.Replace('\', '/')
    if ($relative.StartsWith('./')) { $relative = $relative.Substring(2) }
    if (-not (Test-VoidAgentRelativePath -Path $relative -AllowWildcards)) { return $null }
    try { return ConvertTo-PlanPath (Join-Path $ProjectRoot $relative) } catch { return $null }
}

function Find-Citations {
    param($Indexes, [string[]]$Needles, [string]$CandidatePath, [string]$ProjectRoot)
    $found = [Collections.Generic.List[string]]::new()
    # A needle must stand alone, so 'run-1' never matches inside 'run-10'.
    $patterns = @(foreach ($needle in @($Needles | Where-Object { $_ } | ForEach-Object { ConvertTo-SearchText $_ } | Sort-Object -Unique)) {
        [regex]::new('(?<![a-z0-9._/-])' + [regex]::Escape($needle) + '(?![a-z0-9._-])')
    })
    $candidate = if ($CandidatePath) { ConvertTo-SearchText $CandidatePath } else { $null }
    foreach ($index in @($Indexes)) {
        foreach ($document in $index.Documents) {
            foreach ($pattern in $patterns) {
                if ($pattern.IsMatch($document.Text)) { $found.Add($document.Path); break }
            }
        }
        if (-not $candidate) { continue }
        $root = if ($index.ProjectRoot) { $index.ProjectRoot } else { $ProjectRoot }
        foreach ($reference in $index.References) {
            $resolved = Resolve-ReferencePath $reference $root
            if (-not $resolved) { continue }
            $text = ConvertTo-SearchText $resolved
            if ($text -ceq $candidate -or $candidate.StartsWith("$text/") -or $text.StartsWith("$candidate/")) {
                $found.Add("$($index.Root) evidence '$reference'")
            }
        }
    }
    return @($found | Sort-Object -Unique)
}

function Add-CitationReasons {
    param($Item, $Indexes, [string[]]$Needles, [string]$ProjectRoot)
    foreach ($index in @($Indexes)) {
        if ($index.Problems.Count -gt 0) { Add-Reason $Item 'citation_root_unreadable' $index.Problems[0] }
    }
    $citations = @(Find-Citations $Indexes $Needles $Item.Path $ProjectRoot)
    foreach ($citation in $citations) { if ($Item.Citations.Count -lt 20) { $Item.Citations.Add($citation) } }
    if ($citations.Count -gt 0) { Add-Reason $Item 'cited' $citations[0] }
}

function Read-CleanupPolicy {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Cleanup policy '$Path' does not exist. Plan scans only what a policy declares."
    }
    Assert-VoidAgentJsonDocument -Path $Path -SchemaPath $script:PolicySchema | Out-Null
    $value = (Read-VoidAgentJsonFile -Path $Path).Value
    $thresholds = [ordered]@{}
    foreach ($name in $script:DefaultThresholds.Keys) {
        $thresholds[$name] = [int](Get-Prop (Get-Prop $value 'thresholds') $name $script:DefaultThresholds[$name])
    }

    $projects = @(foreach ($project in @(Get-Prop $value 'projects' @())) {
        $rawRoot = [string]$project.root
        if ($rawRoot -notmatch '^[A-Za-z]:\\' -and -not $rawRoot.StartsWith('\\')) {
            throw "Project root '$rawRoot' must be an absolute Windows path."
        }
        $root = ConvertTo-PlanPath $rawRoot
        $segments = $root.Split('\')
        for ($i = 0; $i -lt $segments.Count - 1; $i++) {
            if ($segments[$i] -ieq 'projects' -and $segments[$i + 1] -ieq 'Unmanaged') {
                throw "Project '$root' belongs to the Unmanaged family, which cleanup rejects."
            }
        }
        $lists = [ordered]@{}
        foreach ($listName in @('attemptRoots', 'recordRoots', 'buildTrees', 'attemptBuildRoots')) {
            $lists[$listName] = @(foreach ($relative in @(Get-Prop $project $listName @())) {
                $text = [string]$relative
                if (-not (Test-VoidAgentRelativePath -Path $text -AllowWildcards:($listName -ceq 'buildTrees'))) {
                    throw "Project '$root' declares the unsafe $listName entry '$text'."
                }
                $text
            })
        }
        [pscustomobject][ordered]@{
            root = $root
            attemptRoots = $lists.attemptRoots; recordRoots = $lists.recordRoots
            buildTrees = $lists.buildTrees; attemptBuildRoots = $lists.attemptBuildRoots
        }
    })
    foreach ($first in $projects) {
        foreach ($second in $projects) {
            if ($first -ne $second -and (Test-Within $first.root $second.root)) {
                throw "Project roots '$($second.root)' and '$($first.root)' overlap."
            }
        }
    }
    $holds = @(foreach ($hold in @(Get-Prop $value 'holds' @())) {
        $rawPath = [string]$hold.path
        if ($rawPath -notmatch '^[A-Za-z]:\\' -and -not $rawPath.StartsWith('\\')) {
            throw "Hold '$rawPath' must be an absolute Windows path."
        }
        [pscustomobject][ordered]@{ path = ConvertTo-PlanPath $rawPath; reason = [string]$hold.reason; date = [string]$hold.date }
    })
    return [pscustomobject]@{
        Thresholds = $thresholds
        Projects = $projects
        Holds = @($holds | ForEach-Object { $_.path })
        Effective = [ordered]@{ thresholds = $thresholds; projects = $projects; holds = $holds }
    }
}

function Get-EntryContentId {
    param($Files, $EmptyDirectories)
    $builder = [Text.StringBuilder]::new()
    foreach ($file in $Files) { [void]$builder.Append("f`t$($file.path)`t$($file.sha256)`t$($file.length)`n") }
    foreach ($directory in $EmptyDirectories) { [void]$builder.Append("d`t$directory`n") }
    $bytes = [Text.Encoding]::UTF8.GetBytes($builder.ToString())
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Get-JsonFiles {
    param([string]$Directory)
    if (-not [IO.Directory]::Exists($Directory)) { return @() }
    $files = [IO.Directory]::GetFiles($Directory, '*.json')
    [Array]::Sort($files, [StringComparer]::OrdinalIgnoreCase)
    return $files
}

function Read-StoreState {
    param([string]$Store, $Holds, $Coverage)
    $state = [pscustomobject]@{
        Exists = [IO.Directory]::Exists($Store); Held = $false
        Entries = [Collections.Generic.List[object]]::new()
        ManifestCounts = @{}
        ManifestProblems = [Collections.Generic.List[string]]::new()
        Ledgers = [Collections.Generic.List[object]]::new()
        LedgerProblems = [Collections.Generic.List[string]]::new()
        Blobs = [Collections.Generic.List[object]]::new()
        BlobByIdentity = @{}
        BlobBySha = @{}
        Leftovers = [Collections.Generic.List[string]]::new()
    }
    if (Find-Hold $Store $Holds) {
        $state.Held = $true
        $Coverage.RootsNotScanned.Add([ordered]@{ path = $Store; reason = 'held' })
        return $state
    }
    if (-not $state.Exists) {
        $Coverage.RootsNotScanned.Add([ordered]@{ path = $Store; reason = 'missing' })
        return $state
    }
    $Coverage.RootsScanned.Add($Store)

    $addShas = {
        param($Files)
        foreach ($sha in @($Files | ForEach-Object { [string]$_.sha256 } | Sort-Object -Unique)) {
            $state.ManifestCounts[$sha] = 1 + [int]$state.ManifestCounts[$sha]
        }
    }
    foreach ($path in @(Get-JsonFiles (Join-Path $Store 'entries'))) {
        if (Find-Hold $path $Holds) { $state.ManifestProblems.Add("held: $path"); continue }
        try {
            Assert-VoidAgentJsonDocument -Path $path -SchemaPath $script:EntrySchema | Out-Null
            $entry = (Read-VoidAgentJsonFile -Path $path).Value
            if ((Get-EntryContentId @($entry.files) @($entry.emptyDirectories)) -cne [string]$entry.contentId) {
                throw 'its content identity does not match its listing'
            }
        }
        catch { $state.ManifestProblems.Add("${path}: $($_.Exception.Message)"); continue }
        & $addShas @($entry.files)
        $state.Entries.Add([pscustomobject]@{
            Key = [string]$entry.key; ContentId = [string]$entry.contentId; Path = $path; Files = @($entry.files)
        })
    }
    foreach ($path in @(Get-JsonFiles (Join-Path $Store 'retired'))) {
        # Until Quarantine defines the retired states, every retired manifest retains its blobs.
        if (Find-Hold $path $Holds) { $state.ManifestProblems.Add("held: $path"); continue }
        try { $retired = (Read-VoidAgentJsonFile -Path $path).Value }
        catch { $state.ManifestProblems.Add("${path}: $($_.Exception.Message)"); continue }
        & $addShas @(Get-Prop $retired 'files' @())
    }
    foreach ($path in @(Get-JsonFiles (Join-Path $Store 'attempts'))) {
        if (Find-Hold $path $Holds) { $state.LedgerProblems.Add("held: $path"); continue }
        try {
            Assert-VoidAgentJsonDocument -Path $path -SchemaPath $script:AttemptSchema | Out-Null
            $ledger = (Read-VoidAgentJsonFile -Path $path).Value
            if ([string]$ledger.attemptId -cne [IO.Path]::GetFileNameWithoutExtension($path)) {
                throw 'its attempt ID differs from its file name'
            }
        }
        catch { $state.LedgerProblems.Add("${path}: $($_.Exception.Message)"); continue }
        $state.Ledgers.Add([pscustomobject]@{ AttemptId = [string]$ledger.attemptId; Uses = @($ledger.uses) })
    }

    $blobRoot = Join-Path $Store 'blobs'
    if ([IO.Directory]::Exists($blobRoot)) {
        $prefixes = [IO.Directory]::GetDirectories($blobRoot)
        [Array]::Sort($prefixes, [StringComparer]::OrdinalIgnoreCase)
        foreach ($prefix in $prefixes) {
            if (Find-Hold $prefix $Holds) { $Coverage.RootsNotScanned.Add([ordered]@{ path = $prefix; reason = 'held' }); continue }
            $files = [IO.Directory]::GetFiles($prefix)
            [Array]::Sort($files, [StringComparer]::OrdinalIgnoreCase)
            foreach ($path in $files) {
                $sha = [IO.Path]::GetFileName($path)
                if ($sha -cnotmatch '^[0-9a-f]{64}$' -or -not $sha.StartsWith([IO.Path]::GetFileName($prefix))) {
                    $Coverage.Notes.Add("Unexpected file in the blob store: $path")
                    continue
                }
                $facts = Get-Facts $path
                if ($null -eq $facts) { $Coverage.UnresolvedReferences.Add("blob identity: $path"); continue }
                $blob = [pscustomobject]@{ Sha = $sha; Path = $path; Facts = $facts }
                $state.Blobs.Add($blob)
                $state.BlobByIdentity[$facts.Identity] = $blob
                $state.BlobBySha[$sha] = $blob
            }
        }
    }
    $temporaryRoot = Join-Path $Store 'tmp'
    if ([IO.Directory]::Exists($temporaryRoot)) {
        $children = [IO.Directory]::GetFileSystemEntries($temporaryRoot)
        [Array]::Sort($children, [StringComparer]::OrdinalIgnoreCase)
        foreach ($child in $children) { $state.Leftovers.Add($child) }
    }
    return $state
}

function Test-BuildTreeInstance {
    param($Project, [string]$Path)
    if (-not (Test-Within $Path $Project.root) -or $Path.Equals($Project.root, $script:Ignore)) { return $false }
    $relative = Get-RelativeText $Project.root $Path
    foreach ($pattern in @($Project.buildTrees)) { if ($relative -like $pattern) { return $true } }
    return $false
}

function Find-Project {
    param($Projects, [string]$Path)
    foreach ($project in @($Projects)) { if (Test-Within $Path $project.root) { return $project } }
    return $null
}

function Test-RefusedTarget {
    param([string]$Path, $Refused)
    $root = [IO.Path]::GetPathRoot($Path)
    if ($Path.Equals($root, $script:Ignore) -or $Path.Equals($root.TrimEnd('\'), $script:Ignore)) { return 'volume root' }
    foreach ($refused in @($Refused)) { if (Test-Within $refused $Path) { return $refused } }
    $segments = $Path.Split('\')
    for ($i = 0; $i -lt $segments.Count; $i++) {
        if ($segments[$i] -ieq '.git') { return '.git contents' }
        if ($segments[$i] -ieq '.claude' -and $i + 1 -lt $segments.Count -and $segments[$i + 1] -ieq 'worktrees') {
            return '.claude/worktrees'
        }
    }
    return $null
}

function Set-RefusedTargets {
    param($Items, $Refused)
    foreach ($item in @($Items)) {
        if (-not (Test-Removable $item)) { continue }
        $final = Get-FinalPath $item.Path
        if (-not $final) { Add-Reason $item 'path_unresolved' $item.Path; continue }
        foreach ($candidate in @($item.Path, $final)) {
            $hit = Test-RefusedTarget $candidate $Refused
            if ($hit) { Add-Reason $item 'refused_target' $hit; break }
        }
    }
}

function Get-ItemBytes {
    param($Item)
    if ($null -eq $Item.Scan) { return 0L }
    return [long](($Item.Scan.Files | Measure-Object -Property Length -Sum).Sum)
}

function Get-WorktreeItems {
    param($Project, $Holds, $Coverage)
    $listing = Invoke-QuietGit $Project.root @('worktree', 'list', '--porcelain')
    if ($listing.Code -ne 0) { $Coverage.UnresolvedReferences.Add("worktree list: $($Project.root)"); return @() }
    $rootHead = Invoke-QuietGit $Project.root @('rev-parse', 'HEAD')
    $blocks = [Collections.Generic.List[object]]::new()
    $current = $null
    foreach ($line in @($listing.Output) + '') {
        if ([string]::IsNullOrEmpty($line)) { if ($null -ne $current) { $blocks.Add($current); $current = $null }; continue }
        if ($line.StartsWith('worktree ')) { $current = [ordered]@{ path = $line.Substring(9); lines = [Collections.Generic.List[string]]::new() } }
        elseif ($null -ne $current) { $current.lines.Add($line) }
    }
    $items = [Collections.Generic.List[object]]::new()
    for ($i = 1; $i -lt $blocks.Count; $i++) {
        $block = $blocks[$i]
        $path = ConvertTo-PlanPath $block.path
        $locked = @($block.lines | Where-Object { $_ -ceq 'locked' -or $_.StartsWith('locked ') }).Count -gt 0
        $prunable = @($block.lines | Where-Object { $_ -ceq 'prunable' -or $_.StartsWith('prunable ') }).Count -gt 0
        $head = @($block.lines | Where-Object { $_.StartsWith('HEAD ') } | ForEach-Object { $_.Substring(5) }) | Select-Object -First 1
        $branch = @($block.lines | Where-Object { $_.StartsWith('branch ') } | ForEach-Object { $_.Substring(7) }) | Select-Object -First 1
        if ($prunable) {
            $item = New-PlanItem 'prunable-worktree-metadata' 'report-only' $path $null $Project.root
            if ($locked) { Add-Reason $item 'locked' $path }
            $item.Report = [ordered]@{ locked = $locked; branch = $branch }
            $items.Add($item)
            continue
        }
        $item = New-PlanItem 'registered-worktree' 'report-only' $path $null $Project.root
        if (Find-Hold $path $Holds) { $item.Held = $true; $items.Add($item); continue }
        # Without this, status refreshes the worktree's index, and a plan must write nothing.
        $status = Invoke-QuietGit $path @('--no-optional-locks', 'status', '--porcelain')
        $ahead = Invoke-QuietGit $path @('rev-list', '--count', '@{u}..HEAD')
        $merged = $null
        if ($head -and $rootHead.Code -eq 0) {
            $ancestor = Invoke-QuietGit $Project.root @('merge-base', '--is-ancestor', $head, [string]$rootHead.Output[0])
            if ($ancestor.Code -eq 0) { $merged = $true } elseif ($ancestor.Code -eq 1) { $merged = $false }
        }
        $item.Report = [ordered]@{
            locked = $locked
            branch = $branch
            dirty = $(if ($status.Code -eq 0) { @($status.Output | Where-Object { $_ }).Count -gt 0 } else { $null })
            ahead = $(if ($ahead.Code -eq 0) { [int]$ahead.Output[0] } else { $null })
            merged = $merged
        }
        $items.Add($item)
    }
    return $items
}

function Get-VoidAgentCleanupPlan {
    [CmdletBinding()]
    param(
        [string]$PolicyPath,
        [string]$StoreRoot,
        [string]$DataRoot,
        [string[]]$Name = @()
    )

    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) { throw 'The cleanup plan is implemented for Windows only.' }
    $now = [DateTime]::UtcNow
    $data = if ($DataRoot) { ConvertTo-PlanPath $DataRoot } else { ConvertTo-PlanPath (Get-VoidAgentDataRoot) }
    $store = if ($StoreRoot) { ConvertTo-PlanPath $StoreRoot } else { Join-Path $data 'shared-store' }
    $policyFile = if ($PolicyPath) { ConvertTo-PlanPath $PolicyPath } else { Join-Path $data 'cleanup-policy.json' }
    $policy = Read-CleanupPolicy $policyFile
    $holds = $policy.Holds
    $thresholds = $policy.Thresholds
    $attemptAge = [TimeSpan]::FromDays($thresholds.attemptAgeDays)
    $grace = [TimeSpan]::FromHours($thresholds.graceHours)
    $platformVersion = [string](Read-VoidAgentVersion -Path (Join-Path $script:InfrastructureRoot 'version.json') `
        -SchemaPath (Join-Path $script:InfrastructureRoot 'schemas\platform\version.schema.json')).version

    $names = @($Name | Where-Object { $_ } | ForEach-Object {
        if ($_ -cmatch $script:KeyPattern) { $_ } else {
            if ($_ -notmatch '^[A-Za-z]:\\' -and -not $_.StartsWith('\\')) { throw "Name '$_' is neither an entry key nor an absolute path." }
            ConvertTo-PlanPath $_
        }
    } | Sort-Object -Unique)
    $usedNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    $coverage = [pscustomobject]@{
        RootsScanned = [Collections.Generic.List[string]]::new()
        RootsNotScanned = [Collections.Generic.List[object]]::new()
        UnresolvedReferences = [Collections.Generic.List[string]]::new()
        UnmatchedNames = [Collections.Generic.List[object]]::new()
        Notes = [Collections.Generic.List[string]]::new()
    }
    $refused = [Collections.Generic.List[string]]::new()
    foreach ($path in @([Environment]::GetFolderPath('UserProfile'), $data, $store)) { if ($path) { $refused.Add((ConvertTo-PlanPath $path)) } }
    foreach ($project in $policy.Projects) {
        $refused.Add($project.root)
        $segments = $project.root.Split('\')
        for ($i = 0; $i -lt $segments.Count - 1; $i++) {
            if ($segments[$i] -ieq 'projects') {
                $refused.Add(($segments[0..$i] -join '\'))
                if ($i + 1 -lt $segments.Count - 1) { $refused.Add(($segments[0..($i + 1)] -join '\')) }
            }
        }
    }

    # Citation roots: every declared record root, plus the platform's continuity folder.
    $continuity = New-CitationIndex (Join-Path $data 'continuity') $null $holds
    $indexesByProject = @{}
    $allIndexes = [Collections.Generic.List[object]]::new()
    $allIndexes.Add($continuity)
    foreach ($project in $policy.Projects) {
        $indexesByProject[$project.root] = @(foreach ($relative in $project.recordRoots) {
            $index = New-CitationIndex (Resolve-VoidAgentContainedPath -Root $project.root -RelativePath $relative) $project.root $holds
            $allIndexes.Add($index)
            $index
        })
    }
    foreach ($index in $allIndexes) {
        if ($index.Problems.Count -gt 0) { $coverage.RootsNotScanned.Add([ordered]@{ path = $index.Root; reason = $index.Problems[0] }) }
        elseif ($index.Present) { $coverage.RootsScanned.Add($index.Root) }
        else { $coverage.RootsNotScanned.Add([ordered]@{ path = $index.Root; reason = 'missing' }) }
    }

    $items = [Collections.Generic.List[object]]::new()
    $state = Read-StoreState $store $holds $coverage
    foreach ($problem in $state.ManifestProblems) { $coverage.UnresolvedReferences.Add("manifest: $problem") }
    foreach ($problem in $state.LedgerProblems) { $coverage.UnresolvedReferences.Add("ledger: $problem") }
    $buildUses = @($state.Ledgers | ForEach-Object { $ledger = $_; @($ledger.Uses) | ForEach-Object { [pscustomobject]@{ AttemptId = $ledger.AttemptId; Use = $_ } } })
    $heldLedgerPath = @($buildUses | Where-Object { [string]$_.Use.operation -ceq 'adopt' -and (Find-Hold (ConvertTo-PlanPath ([string]$_.Use.path)) $holds) }).Count -gt 0

    # --- Store leftovers and unused blobs.
    foreach ($leftover in $state.Leftovers) {
        $item = New-PlanItem 'store-leftover' 'automatic' $leftover
        if (Find-Hold $leftover $holds) { $item.Held = $true; $items.Add($item); continue }
        $item.Scan = Invoke-TreeScan $leftover $holds
        Add-ScanReasons $item
        if (($now - $item.Scan.NewestWrite) -lt $grace) { Add-Reason $item 'too_recent' }
        $items.Add($item)
    }
    foreach ($blob in $state.Blobs) {
        if ($blob.Facts.Links -ne 1 -or $state.ManifestCounts.ContainsKey($blob.Sha)) { continue }
        $item = New-PlanItem 'unused-blob' 'automatic' $blob.Path
        $item.Scan = Invoke-TreeScan $blob.Path $holds
        if ($state.ManifestProblems.Count -gt 0) { Add-Reason $item 'manifests_unreadable' $state.ManifestProblems[0] }
        if ($heldLedgerPath) { Add-Reason $item 'held_ledger_path' }
        if ($state.LedgerProblems.Count -gt 0 -and @($holds).Count -gt 0) { Add-Reason $item 'ledger_invalid' $state.LedgerProblems[0] }
        if (($now - [IO.File]::GetCreationTimeUtc($blob.Path)) -lt $grace) { Add-Reason $item 'too_recent' }
        if ($item.Reasons.Count -eq 0 -and (Get-VoidAgentFileHash -Path $blob.Path) -cne $blob.Sha) {
            Add-Reason $item 'blob_damaged' 'its content does not match its identity'
        }
        $items.Add($item)
    }

    # --- Attempts, per declared attempt root.
    $gitByProject = @{}
    $attemptItems = [Collections.Generic.List[object]]::new()
    foreach ($project in $policy.Projects) {
        if (Find-Hold $project.root $holds) { $coverage.RootsNotScanned.Add([ordered]@{ path = $project.root; reason = 'held' }); continue }
        if (-not [IO.Directory]::Exists($project.root)) { $coverage.RootsNotScanned.Add([ordered]@{ path = $project.root; reason = 'missing' }); continue }
        $git = Get-GitContext $project.root
        $gitByProject[$project.root] = $git
        $dependencies = @($indexesByProject[$project.root]) + $continuity
        foreach ($relative in $project.attemptRoots) {
            $attemptRoot = Resolve-VoidAgentContainedPath -Root $project.root -RelativePath $relative
            if (Find-Hold $attemptRoot $holds) { $coverage.RootsNotScanned.Add([ordered]@{ path = $attemptRoot; reason = 'held' }); continue }
            if (-not [IO.Directory]::Exists($attemptRoot)) { $coverage.RootsNotScanned.Add([ordered]@{ path = $attemptRoot; reason = 'missing' }); continue }
            $coverage.RootsScanned.Add($attemptRoot)
            $children = [IO.Directory]::GetFileSystemEntries($attemptRoot)
            [Array]::Sort($children, [StringComparer]::OrdinalIgnoreCase)
            $rootItems = [Collections.Generic.List[object]]::new()
            foreach ($child in $children) {
                $item = New-PlanItem 'attempt' 'automatic' $child $null $project.root
                $item.AttemptIds.Add([IO.Path]::GetFileName($child))
                if (Find-Hold $child $holds) { $item.Held = $true; $rootItems.Add($item); continue }
                $attributes = [IO.File]::GetAttributes($child)
                if (-not ($attributes -band [IO.FileAttributes]::Directory)) { continue }
                $item.Scan = Invoke-TreeScan $child $holds
                Add-ScanReasons $item
                foreach ($use in $buildUses) {
                    if ((Test-Within (ConvertTo-PlanPath ([string]$use.Use.path)) $child) -and -not $item.AttemptIds.Contains($use.AttemptId)) {
                        $item.AttemptIds.Add($use.AttemptId)
                    }
                }
                if (($now - $item.Scan.NewestWrite) -lt $attemptAge) { Add-Reason $item 'too_recent' }
                Add-TrackedReason $item $git $project.root
                Add-CitationReasons $item $dependencies (@($child, (Get-RelativeText $project.root $child)) + @($item.AttemptIds)) $project.root
                $rootItems.Add($item)
            }
            # A held attempt's age is unknown, so it is assumed to be among the newest.
            $keep = [Math]::Max(0, $thresholds.keepNewestAttempts - @($rootItems | Where-Object { $_.Held }).Count)
            $newest = @($rootItems | Where-Object { -not $_.Held } |
                Sort-Object @{ Expression = { $_.Scan.NewestWrite }; Descending = $true }, @{ Expression = { $_.Path } } |
                Select-Object -First $keep)
            foreach ($item in $newest) { Add-Reason $item 'kept_newest' }
            foreach ($item in $rootItems) {
                if ($names -contains $item.Path) {
                    [void]$usedNames.Add($item.Path)
                    if ($item.Reasons.Count -eq 1 -and $item.Reasons[0] -ceq 'cited') {
                        $item.Class = 'cited-attempt'; $item.Reach = 'named'
                        $item.Reasons.Clear(); $item.Details.Clear()
                    }
                    elseif ($item.Held -or $item.Reasons.Count -gt 0) {
                        $coverage.UnmatchedNames.Add([ordered]@{ name = $item.Path; reason = 'naming an attempt overrides only a citation' })
                    }
                }
                $items.Add($item); $attemptItems.Add($item)
            }
        }
    }
    Set-RefusedTargets $attemptItems $refused
    $attemptsById = @{}
    foreach ($item in $attemptItems) {
        foreach ($id in $item.AttemptIds) {
            if (-not $attemptsById.ContainsKey($id)) { $attemptsById[$id] = [Collections.Generic.List[object]]::new() }
            $attemptsById[$id].Add($item)
        }
    }

    # --- Registered build trees, from the attempt ledgers.
    $registered = [ordered]@{}
    foreach ($use in @($buildUses | Where-Object { [string]$_.Use.operation -ceq 'build' })) {
        $path = ConvertTo-PlanPath ([string]$use.Use.path)
        $key = $path.ToLowerInvariant()
        if (-not $registered.Contains($key)) { $registered[$key] = [pscustomobject]@{ Path = $path; Ids = [Collections.Generic.List[string]]::new() } }
        if (-not $registered[$key].Ids.Contains($use.AttemptId)) { $registered[$key].Ids.Add($use.AttemptId) }
    }
    foreach ($key in @($registered.Keys | Sort-Object)) {
        $tree = $registered[$key]
        $item = New-PlanItem 'registered-build-tree' 'automatic' $tree.Path
        foreach ($id in @($tree.Ids | Sort-Object)) { $item.ListedBy.Add($id) }
        if ($state.LedgerProblems.Count -gt 0) { Add-Reason $item 'ledger_invalid' $state.LedgerProblems[0] }
        $project = Find-Project $policy.Projects $tree.Path
        if ($null -eq $project) { Add-Reason $item 'outside_attempt_build_roots' $tree.Path; $items.Add($item); continue }
        $item.Project = $project.root
        if (@($attemptItems | Where-Object { Test-Within $tree.Path $_.Path }).Count -gt 0) {
            $coverage.Notes.Add("Registered build tree inside an attempt folder, covered by that attempt: $($tree.Path)")
            continue
        }
        $insideRoot = $false
        foreach ($relative in $project.attemptBuildRoots) {
            $buildRoot = Resolve-VoidAgentContainedPath -Root $project.root -RelativePath $relative
            if ((Test-Within $tree.Path $buildRoot) -and -not $tree.Path.Equals($buildRoot, $script:Ignore)) { $insideRoot = $true }
        }
        if (Test-BuildTreeInstance $project $tree.Path) { Add-Reason $item 'declared_build_tree' $tree.Path }
        if (-not $insideRoot) { Add-Reason $item 'outside_attempt_build_roots' $tree.Path }
        if ($item.Reasons.Count -gt 0) { $items.Add($item); continue }
        if (Find-Hold $tree.Path $holds) { $item.Held = $true; $items.Add($item); continue }
        if (-not [IO.Directory]::Exists($tree.Path)) {
            $coverage.UnresolvedReferences.Add("registered build tree no longer exists: $($tree.Path)")
            continue
        }
        $item.Scan = Invoke-TreeScan $tree.Path $holds
        Add-ScanReasons $item
        if (($now - $item.Scan.NewestWrite) -lt $attemptAge) { Add-Reason $item 'too_recent' }
        Add-TrackedReason $item $gitByProject[$project.root] $project.root
        $dependencies = @($indexesByProject[$project.root]) + $continuity
        Add-CitationReasons $item $dependencies (@($tree.Path, (Get-RelativeText $project.root $tree.Path)) + @($item.ListedBy)) $project.root
        foreach ($id in $item.ListedBy) {
            if (-not $attemptsById.ContainsKey($id)) { Add-Reason $item 'listing_attempt_unknown' $id }
            elseif (@($attemptsById[$id] | Where-Object { -not (Test-Removable $_) }).Count -gt 0) { Add-Reason $item 'listing_attempt_kept' $id }
        }
        $items.Add($item)
    }

    # --- Named instances: sealed entries, build trees, and orphan worktree folders.
    foreach ($requested in $names) {
        if ($usedNames.Contains($requested)) { continue }
        if ($requested -cmatch $script:KeyPattern) {
            $entry = @($state.Entries | Where-Object { $_.Key -ceq $requested }) | Select-Object -First 1
            if ($null -eq $entry) { $coverage.UnmatchedNames.Add([ordered]@{ name = $requested; reason = 'no sealed entry has this key' }); continue }
            [void]$usedNames.Add($requested)
            $item = New-PlanItem 'sealed-entry' 'named' $entry.Path $entry.Key
            $item.Scan = Invoke-TreeScan $entry.Path $holds
            if ($state.LedgerProblems.Count -gt 0) { Add-Reason $item 'ledger_invalid' $state.LedgerProblems[0] }
            Add-CitationReasons $item $allIndexes @("shared-entry:$($entry.ContentId)") $null
            foreach ($use in @($buildUses | Where-Object { [string]$_.Use.contentId -ceq $entry.ContentId })) {
                $usePath = ConvertTo-PlanPath ([string]$use.Use.path)
                if (Find-Hold $usePath $holds) { Add-Reason $item 'held_ledger_path' $usePath }
                elseif (Test-Path -LiteralPath $usePath) { Add-Reason $item 'ledger_path_exists' $usePath }
            }
            $items.Add($item)
            continue
        }
        $project = Find-Project $policy.Projects $requested
        if ($null -eq $project) { $coverage.UnmatchedNames.Add([ordered]@{ name = $requested; reason = 'outside every declared project' }); continue }
        $dependencies = @($indexesByProject[$project.root]) + $continuity
        $git = $gitByProject[$project.root]
        if ($null -eq $git) { $coverage.UnmatchedNames.Add([ordered]@{ name = $requested; reason = 'its project was not scanned' }); continue }
        if (Test-BuildTreeInstance $project $requested) {
            [void]$usedNames.Add($requested)
            $item = New-PlanItem 'build-tree' 'named' $requested $null $project.root
            if (Find-Hold $requested $holds) { $item.Held = $true; $items.Add($item); continue }
            if (-not [IO.Directory]::Exists($requested)) { $coverage.UnmatchedNames.Add([ordered]@{ name = $requested; reason = 'missing' }); continue }
            $item.Scan = Invoke-TreeScan $requested $holds
            Add-ScanReasons $item
            if (-not $git.IsRepository) { Add-Reason $item 'not_git_ignored' 'the project is not a Git repository' }
            else {
                $ignored = Invoke-QuietGit $project.root @('check-ignore', '-q', '--', ((Get-RelativeText $project.root $requested) + '/'))
                if ($ignored.Code -eq 1) { Add-Reason $item 'not_git_ignored' $requested }
                elseif ($ignored.Code -ne 0) { Add-Reason $item 'git_failed' 'check-ignore' }
            }
            Add-TrackedReason $item $git $project.root
            Add-CitationReasons $item $dependencies @($requested, (Get-RelativeText $project.root $requested)) $project.root
            $items.Add($item)
            continue
        }
        if (Find-Hold $requested $holds) { $coverage.UnmatchedNames.Add([ordered]@{ name = $requested; reason = 'held' }); continue }
        $gitFile = Join-Path $requested '.git'
        if (-not (Test-Path -LiteralPath $gitFile -PathType Leaf)) {
            $coverage.UnmatchedNames.Add([ordered]@{ name = $requested; reason = 'matches no named class' })
            continue
        }
        [void]$usedNames.Add($requested)
        $item = New-PlanItem 'orphan-worktree' 'named-quarantine-only' $requested $null $project.root
        $declared = $false
        foreach ($relative in @($project.attemptRoots) + @($project.attemptBuildRoots)) {
            $root = Resolve-VoidAgentContainedPath -Root $project.root -RelativePath $relative
            if ((Test-Within $requested $root) -and -not $requested.Equals($root, $script:Ignore)) { $declared = $true }
        }
        if (-not $declared) { Add-Reason $item 'outside_declared_root' $requested }
        $pointer = ([IO.File]::ReadAllText($gitFile)).Trim()
        if ($pointer -notmatch '^gitdir:\s*(.+)$') { Add-Reason $item 'unreadable' "$gitFile does not name a gitdir" }
        else {
            $gitDirectory = $Matches[1].Trim()
            if (-not [IO.Path]::IsPathRooted($gitDirectory)) { $gitDirectory = Join-Path $requested $gitDirectory }
            if (Test-Path -LiteralPath $gitDirectory) { Add-Reason $item 'worktree_registered' $gitDirectory }
        }
        $item.Scan = Invoke-TreeScan $requested $holds
        Add-ScanReasons $item -AllowRootGit
        # The pointer file leaves with the folder, so its bytes count with it.
        $item.Scan.Files.Add([IO.FileInfo]::new($gitFile))
        Add-CitationReasons $item $dependencies @($requested, (Get-RelativeText $project.root $requested)) $project.root
        $items.Add($item)
    }

    # --- Worktrees are reported, never removed by this tool.
    foreach ($project in $policy.Projects) {
        $git = $gitByProject[$project.root]
        if ($null -ne $git -and $git.IsRepository -and $git.Root.Equals($project.root, $script:Ignore)) {
            foreach ($item in @(Get-WorktreeItems $project $holds $coverage)) { $items.Add($item) }
        }
    }

    Set-RefusedTargets $items $refused
    $removable = @($items | Where-Object { Test-Removable $_ } | Sort-Object { $_.Path.Length })
    foreach ($inner in $removable) {
        foreach ($outer in $removable) {
            if ($inner -ne $outer -and -not $inner.Path.Equals($outer.Path, $script:Ignore) -and (Test-Within $inner.Path $outer.Path)) {
                Add-Reason $inner 'contained_in_other_item' $outer.Path
                break
            }
        }
    }

    # --- Bytes. A file identity is reclaimable only when every one of its links is in the removal set.
    $ordered = @($items | Sort-Object @{ Expression = { [Array]::IndexOf($script:ClassOrder, $_.Class) } }, @{ Expression = { $_.Path } }, @{ Expression = { $_.Key } })
    $identities = @{}
    foreach ($item in @($ordered | Where-Object { (Test-Removable $_) -and $null -ne $_.Scan })) {
        foreach ($file in @($item.Scan.Files)) {
            $facts = Get-Facts $file.FullName
            if ($null -eq $facts) { $item.UnknownIdentities++; continue }
            if (-not $identities.ContainsKey($facts.Identity)) {
                $identities[$facts.Identity] = [pscustomobject]@{ Links = [long]$facts.Links; Count = 0L; Length = [long]$file.Length; Owner = $item }
            }
            $identities[$facts.Identity].Count++
        }
    }
    $reclaimable = 0L; $afterBlobCycle = 0L
    $afterIdentities = [Collections.Generic.HashSet[string]]::new()
    foreach ($identity in @($identities.Keys | Sort-Object)) {
        $value = $identities[$identity]
        if ($value.Count -ge $value.Links) {
            $value.Owner.ReclaimableBytes += $value.Length
            $reclaimable += $value.Length
        }
        elseif ($value.Count -eq $value.Links - 1 -and $state.BlobByIdentity.ContainsKey($identity) -and
            -not $state.ManifestCounts.ContainsKey($state.BlobByIdentity[$identity].Sha)) {
            $afterBlobCycle += $value.Length
            [void]$afterIdentities.Add($identity)
        }
    }
    foreach ($item in @($ordered | Where-Object { $_.Class -ceq 'sealed-entry' -and (Test-Removable $_) })) {
        $entry = @($state.Entries | Where-Object { $_.Key -ceq $item.Key }) | Select-Object -First 1
        foreach ($file in @($entry.Files | Sort-Object -Property sha256 -Unique)) {
            $sha = [string]$file.sha256
            if ([int]$state.ManifestCounts[$sha] -ne 1 -or -not $state.BlobBySha.ContainsKey($sha)) { continue }
            $blob = $state.BlobBySha[$sha]
            if ($blob.Facts.Links -eq 1 -and $afterIdentities.Add($blob.Facts.Identity)) { $afterBlobCycle += [long]$file.length }
        }
    }

    $blockedBytes = [ordered]@{}
    $planItems = [Collections.Generic.List[object]]::new()
    $hashItems = [Collections.Generic.List[object]]::new()
    $logicalTotal = 0L; $unknownTotal = 0L
    $counts = [ordered]@{ eligible = 0; named = 0; blocked = 0; held = 0; 'report-only' = 0 }
    foreach ($item in $ordered) {
        $verdict = Get-Verdict $item
        $counts[$verdict]++
        $bytes = Get-ItemBytes $item
        if ($verdict -ceq 'blocked') {
            foreach ($reason in @($item.Reasons | Sort-Object)) { $blockedBytes[$reason] = [long]$blockedBytes[$reason] + $bytes }
        }
        if (Test-Removable $item) { $logicalTotal += $bytes; $unknownTotal += $item.UnknownIdentities }
        $identity = if ($null -ne $item.Scan) {
            $facts = Get-Facts $item.Path
            [ordered]@{
                fileId = $(if ($facts) { $facts.Identity } else { $null })
                fileCount = [long]$item.Scan.Files.Count
                logicalBytes = $bytes
            }
        } else { $null }
        $entry = [ordered]@{
            class = $item.Class; reach = $item.Reach; verdict = $verdict
            path = $item.Path; key = $item.Key; project = $item.Project
            reasons = @($item.Reasons); details = @($item.Details)
            attemptIds = @($item.AttemptIds | Sort-Object -Unique); listedBy = @($item.ListedBy)
            citations = @($item.Citations)
            identity = $identity
            reclaimableBytes = [long]$item.ReclaimableBytes
            report = $item.Report
        }
        $hashItems.Add($entry)
        $output = [ordered]@{}
        foreach ($property in $entry.Keys) { $output[$property] = $entry[$property] }
        if ($null -ne $identity) {
            $timed = [ordered]@{}
            foreach ($property in $identity.Keys) { $timed[$property] = $identity[$property] }
            $timed.newestWrite = $item.Scan.NewestWrite.ToString('o')
            $output.identity = $timed
        }
        $planItems.Add([pscustomobject]$output)
    }

    $hashSource = [ordered]@{
        contractId = $script:ContractId; platformVersion = $platformVersion
        dataRoot = $data; storeRoot = $store; policy = $policy.Effective; names = @($names); items = @($hashItems)
    } | ConvertTo-Json -Depth 30 -Compress
    $planHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($hashSource))).ToLowerInvariant()

    return [pscustomobject][ordered]@{
        status = 'plan'
        contractId = $script:ContractId
        planHash = $planHash
        implementedStages = @('plan')
        generatedAt = $now.ToString('o')
        validUntil = $now.AddHours($thresholds.planValidityHours).ToString('o')
        platformVersion = $platformVersion
        policyPath = $policyFile
        dataRoot = $data
        storeRoot = $store
        names = @($names)
        thresholds = $thresholds
        totals = [ordered]@{
            itemCount = $planItems.Count
            eligible = $counts.eligible; named = $counts.named; blocked = $counts.blocked
            held = $counts.held; reportOnly = $counts.'report-only'
            logicalBytes = $logicalTotal
            reclaimableBytes = $reclaimable
            blockedBytes = $blockedBytes
            reclaimableAfterBlobCycle = $afterBlobCycle
            unknownIdentityFiles = $unknownTotal
        }
        coverage = [ordered]@{
            rootsScanned = @($coverage.RootsScanned | Sort-Object -Unique)
            rootsNotScanned = @($coverage.RootsNotScanned)
            unresolvedReferences = @($coverage.UnresolvedReferences)
            unmatchedNames = @($coverage.UnmatchedNames)
            notes = @($coverage.Notes)
        }
        items = @($planItems)
    }
}

. (Join-Path $PSScriptRoot 'WorkRoots.ps1')
. (Join-Path $PSScriptRoot 'Retention.ps1')
. (Join-Path $PSScriptRoot 'BuildOutputs.ps1')
. (Join-Path $PSScriptRoot 'BuildSeeds.ps1')

Export-ModuleMember -Function @(
    'Get-VoidAgentCleanupPlan', 'Get-VoidAgentCleanupPolicyVersion', 'Get-VoidAgentCleanupReport',
    'Invoke-VoidAgentCleanupSweep', 'New-VoidAgentCleanupItem', 'Close-VoidAgentCleanupItem',
    'Complete-VoidAgentBuildOutput', 'Get-VoidAgentPackageProof', 'Invoke-VoidAgentReceiptMaintenance',
    'Add-VoidAgentCleanupUse', 'Remove-VoidAgentCleanupUse', 'Get-VoidAgentCleanupIdentity'
)
