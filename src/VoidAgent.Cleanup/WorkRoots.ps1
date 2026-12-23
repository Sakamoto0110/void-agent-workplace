# void.workspace-cleanup/2: work roots, review roots, adoption, item records, declared uses and the sweep.
# Dot-sourced by VoidAgent.Cleanup.psm1, whose path, hold and Git helpers it reuses.

$script:ContractId2 = 'void.workspace-cleanup/2'
$script:PolicySchema2 = Join-Path $script:InfrastructureRoot 'schemas\platform\cleanup-policy-2.schema.json'
$script:DefaultThresholds2 = [ordered]@{ idleDays = 7; keepDays = 30; receiptDays = 90 }
$script:ItemNamePattern = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
$script:RecordName = 'vaw-item.json'
$script:ClaimName = 'vaw-delete-claim.json'
$script:KeepName = 'vaw-keep.json'
$script:Outcomes = @('succeeded', 'failed', 'cancelled')

if ($IsWindows -and -not ('VoidAgent.CleanupSweepNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace VoidAgent {
    public sealed class CleanupMultiLink { public string Path; public string Identity; public uint Links; public long Length; }
    public sealed class CleanupScanResult {
        public long Files, Directories, Bytes, SingleLinkBytes;
        public DateTime NewestActivity = DateTime.MinValue;
        public List<string> GitEntries = new List<string>();
        public List<string> ReparsePoints = new List<string>();
        public List<string> ProtectedEntries = new List<string>();
        public List<string> Errors = new List<string>();
        public List<string> KeepMarkers = new List<string>();
        public List<CleanupMultiLink> MultiLinks = new List<CleanupMultiLink>();
    }
    public static class CleanupSweepNative {
        [StructLayout(LayoutKind.Sequential)]
        private struct Info {
            public uint Attributes;
            public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
            public uint VolumeSerial, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct Disposition { public uint Flags; }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out Info info);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle handle, int infoClass, byte[] info, uint size);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFileInformationByHandle(SafeFileHandle handle, int infoClass, ref Disposition info, uint size);
        private const uint ReadAttributes = 0x80, DeleteAccess = 0x10000, ShareAll = 7, OpenExisting = 3;
        private const uint BackupSemantics = 0x02000000, OpenReparsePoint = 0x00200000;
        // FILE_DISPOSITION_FLAG_DELETE | POSIX_SEMANTICS | IGNORE_READONLY_ATTRIBUTE: unlinks one name and changes no attribute.
        private const uint DeleteFlags = 0x1 | 0x2 | 0x10;
        private const int FileIdInfo = 18, FileDispositionInfoEx = 21;

        public static string Extended(string path) {
            if (path.StartsWith(@"\\?\")) return path;
            if (path.StartsWith(@"\\")) return @"\\?\UNC\" + path.Substring(2);
            return @"\\?\" + path;
        }
        private static SafeFileHandle Open(string path, uint access) {
            return CreateFileW(Extended(path), access, ShareAll, IntPtr.Zero, OpenExisting, BackupSemantics | OpenReparsePoint, IntPtr.Zero);
        }
        private static string FileId(SafeFileHandle handle, out uint links, out DateTime created) {
            links = 0; created = DateTime.MinValue;
            Info info;
            if (!GetFileInformationByHandle(handle, out info)) return null;
            byte[] id = new byte[24];
            if (!GetFileInformationByHandleEx(handle, FileIdInfo, id, 24)) return null;
            links = info.Links;
            long time = ((long)(uint)info.Created.dwHighDateTime << 32) | (uint)info.Created.dwLowDateTime;
            created = DateTime.FromFileTimeUtc(time);
            return BitConverter.ToUInt64(id, 0).ToString("X16") + ":" + Convert.ToHexString(id, 8, 16);
        }
        // Volume serial number, 128-bit file ID and creation time of a file or folder, without following a link.
        public static string Identity(string path) {
            using (SafeFileHandle handle = Open(path, ReadAttributes)) {
                if (handle.IsInvalid) return null;
                uint links; DateTime created;
                string id = FileId(handle, out links, out created);
                return id == null ? null : id + ":" + created.ToString("yyyy-MM-ddTHH:mm:ss.fffffffZ");
            }
        }
        public static bool IsCoordinationName(string name) {
            return name.StartsWith("vaw-", StringComparison.OrdinalIgnoreCase);
        }
        private static readonly HashSet<string> ProtectedFolders = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            ".governance", "worktrees", "sdk", "sdks", "toolchain", "toolchains", "compiler", "compilers"
        };
        private static bool IsProtectedEntry(FileSystemInfo entry, bool top) {
            if ((entry.Attributes & FileAttributes.Directory) != 0)
                return ProtectedFolders.Contains(entry.Name) || IsCoordinationName(entry.Name);
            if (!IsCoordinationName(entry.Name)) return false;
            if (!top) return true;
            return !entry.Name.Equals("vaw-item.json", StringComparison.OrdinalIgnoreCase)
                && !entry.Name.Equals("vaw-delete-claim.json", StringComparison.OrdinalIgnoreCase)
                && !entry.Name.Equals("vaw-keep.json", StringComparison.OrdinalIgnoreCase)
                && !(entry.Name.StartsWith("vaw-use-", StringComparison.OrdinalIgnoreCase)
                    && entry.Name.EndsWith(".json", StringComparison.OrdinalIgnoreCase));
        }
        private static List<FileSystemInfo> Children(string directory) {
            EnumerationOptions options = new EnumerationOptions {
                RecurseSubdirectories = false, IgnoreInaccessible = false, AttributesToSkip = 0, ReturnSpecialDirectories = false
            };
            return new List<FileSystemInfo>(new DirectoryInfo(directory).EnumerateFileSystemInfos("*", options));
        }
        private static void Touch(CleanupScanResult result, DateTime value) {
            if (value > result.NewestActivity) result.NewestActivity = value;
        }
        // Reads names, attributes, times and sizes; never follows a reparse point and never enters an excluded path.
        public static CleanupScanResult Scan(string root, string[] excluded, bool readLinks) {
            CleanupScanResult result = new CleanupScanResult();
            HashSet<string> skip = new HashSet<string>(excluded ?? new string[0], StringComparer.OrdinalIgnoreCase);
            Stack<string> pending = new Stack<string>();
            pending.Push(root);
            while (pending.Count > 0) {
                string directory = pending.Pop();
                bool top = string.Equals(directory, root, StringComparison.OrdinalIgnoreCase);
                List<FileSystemInfo> entries;
                try { entries = Children(directory); }
                catch (Exception e) { result.Errors.Add(directory + ": " + e.Message); continue; }
                foreach (FileSystemInfo entry in entries) {
                    string full = entry.FullName;
                    if (skip.Contains(full)) continue;
                    FileAttributes attributes = entry.Attributes;
                    if ((attributes & FileAttributes.ReparsePoint) != 0) { result.ReparsePoints.Add(full); continue; }
                    if (string.Equals(entry.Name, ".git", StringComparison.OrdinalIgnoreCase)) { result.GitEntries.Add(full); continue; }
                    if (IsProtectedEntry(entry, top)) result.ProtectedEntries.Add(full);
                    if (!(top && IsCoordinationName(entry.Name))) {
                        Touch(result, entry.CreationTimeUtc);
                        Touch(result, entry.LastWriteTimeUtc);
                    }
                    if ((attributes & FileAttributes.Directory) != 0) { result.Directories++; pending.Push(full); continue; }
                    long length = ((FileInfo)entry).Length;
                    result.Files++;
                    result.Bytes += length;
                    if (string.Equals(entry.Name, "vaw-keep.json", StringComparison.OrdinalIgnoreCase)) result.KeepMarkers.Add(full);
                    if (!readLinks) continue;
                    using (SafeFileHandle handle = Open(full, ReadAttributes)) {
                        if (handle.IsInvalid) { result.Errors.Add(full + ": identity unreadable (" + Marshal.GetLastWin32Error() + ")"); continue; }
                        uint links; DateTime created;
                        string id = FileId(handle, out links, out created);
                        if (id == null) { result.Errors.Add(full + ": identity unreadable"); continue; }
                        if (links > 1) result.MultiLinks.Add(new CleanupMultiLink { Path = full, Identity = id, Links = links, Length = length });
                        else result.SingleLinkBytes += length;
                    }
                }
            }
            return result;
        }
        // Removes one name. The attributes of the file, and of every other link to it, stay unchanged.
        public static int DeleteEntry(string path) {
            using (SafeFileHandle handle = Open(path, DeleteAccess | ReadAttributes)) {
                if (handle.IsInvalid) return Marshal.GetLastWin32Error();
                Disposition disposition = new Disposition { Flags = DeleteFlags };
                if (SetFileInformationByHandle(handle, FileDispositionInfoEx, ref disposition, 4)) return 0;
                return Marshal.GetLastWin32Error();
            }
        }
        // Deletes everything inside root except its top-level vaw- files. Returns the first failure, or null.
        public static string DeleteContent(string root) { return DeleteInside(root, true); }
        private static string DeleteInside(string directory, bool top) {
            List<FileSystemInfo> entries;
            try { entries = Children(directory); }
            catch (Exception e) { return directory + ": " + e.Message; }
            foreach (FileSystemInfo entry in entries) {
                bool isDirectory = (entry.Attributes & FileAttributes.Directory) != 0;
                if ((entry.Attributes & FileAttributes.ReparsePoint) != 0) return entry.FullName + ": reparse point";
                if (IsProtectedEntry(entry, top)) return entry.FullName + ": protected entry";
                if (top && !isDirectory && IsCoordinationName(entry.Name)) continue;
                if (entry.Name.Equals(".git", StringComparison.OrdinalIgnoreCase) ||
                    entry.Name.Equals("vaw-keep.json", StringComparison.OrdinalIgnoreCase) ||
                    entry.Name.StartsWith("vaw-use-", StringComparison.OrdinalIgnoreCase))
                    return entry.FullName + ": protected entry";
                if (isDirectory) {
                    string inner = DeleteInside(entry.FullName, false);
                    if (inner != null) return inner;
                }
                int code = DeleteEntry(entry.FullName);
                if (code != 0) return entry.FullName + ": Win32 error " + code;
            }
            return null;
        }
    }
}
'@
}

function ConvertTo-UtcValue {
    # ConvertFrom-Json may already have turned an ISO text into a DateTime.
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTime]) {
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) { return [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc) }
        return $Value.ToUniversalTime()
    }
    if ($Value -is [DateTimeOffset]) { return $Value.UtcDateTime }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal
    if ([DateTimeOffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed.UtcDateTime
    }
    return $null
}

function ConvertTo-AbsolutePolicyPath {
    param([string]$Text, [string]$Label)
    if ($Text -notmatch '^[A-Za-z]:\\' -and -not $Text.StartsWith('\\')) { throw "$Label '$Text' must be an absolute Windows path." }
    return ConvertTo-PlanPath $Text
}

function Get-Sum {
    param($Items, [string]$Property)
    $total = 0L
    foreach ($entry in @($Items)) { if ($null -ne $entry) { $total += [long]$entry.$Property } }
    return $total
}

function Get-TextHash {
    param([byte[]]$Bytes)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-CleanupPaths {
    param([string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot)
    $data = if ($DataRoot) { ConvertTo-PlanPath $DataRoot } else { ConvertTo-PlanPath (Get-VoidAgentDataRoot) }
    return [pscustomobject]@{
        Data = $data
        Store = $(if ($StoreRoot) { ConvertTo-PlanPath $StoreRoot } else { Join-Path $data 'shared-store' })
        Policy = $(if ($PolicyPath) { ConvertTo-PlanPath $PolicyPath } else { Join-Path $data 'cleanup-policy.json' })
    }
}

function Get-VoidAgentCleanupPolicyVersion {
    [CmdletBinding()]
    param([string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot)
    $paths = Get-CleanupPaths $PolicyPath $StoreRoot $DataRoot
    if (-not (Test-Path -LiteralPath $paths.Policy -PathType Leaf)) { return 1 }
    try { $value = (Read-VoidAgentJsonFile -Path $paths.Policy).Value } catch { return 1 }
    return [int](Get-Prop $value 'schemaVersion' 1)
}

function Assert-AllowedRoot {
    param([string]$Path, [string]$ProjectRoot, $Forbidden)
    if ($Path.Equals($ProjectRoot, $script:Ignore)) { throw "Root '$Path' may not be its project root." }
    $hit = Test-RefusedTarget $Path @()
    if ($hit) { throw "Root '$Path' is not allowed: $hit." }
    foreach ($inside in @('.git', '.claude\worktrees')) {
        if (Test-Within (Join-Path $ProjectRoot $inside) $Path) { throw "Root '$Path' may not contain $inside." }
    }
    foreach ($other in @($Forbidden)) {
        if ((Test-Within $Path $other) -or (Test-Within $other $Path)) { throw "Root '$Path' overlaps '$other'." }
    }
}

function Read-CleanupPolicy2 {
    param([string]$Path, [string]$Data, [string]$Store)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Cleanup policy '$Path' does not exist." }
    Assert-VoidAgentJsonDocument -Path $Path -SchemaPath $script:PolicySchema2 | Out-Null
    $bytes = [IO.File]::ReadAllBytes($Path)
    $value = (Read-VoidAgentJsonFile -Path $Path).Value
    $thresholds = [ordered]@{}
    foreach ($name in $script:DefaultThresholds2.Keys) {
        $thresholds[$name] = [int](Get-Prop (Get-Prop $value 'thresholds') $name $script:DefaultThresholds2[$name])
    }
    $projects = @(foreach ($project in @(Get-Prop $value 'projects' @())) {
        $root = ConvertTo-AbsolutePolicyPath ([string]$project.root) 'Project root'
        $segments = $root.Split('\')
        for ($i = 0; $i -lt $segments.Count - 1; $i++) {
            if ($segments[$i] -ieq 'projects' -and $segments[$i + 1] -ieq 'Unmanaged') {
                throw "Project '$root' belongs to the Unmanaged family, which cleanup rejects."
            }
        }
        $lists = @{}
        foreach ($listName in @('workRoots', 'reviewRoots')) {
            $lists[$listName] = @(foreach ($relative in @(Get-Prop $project $listName @())) {
                $text = [string]$relative
                if (-not (Test-VoidAgentRelativePath -Path $text)) { throw "Project '$root' declares the unsafe $listName entry '$text'." }
                $full = ConvertTo-PlanPath (Resolve-VoidAgentContainedPath -Root $root -RelativePath $text)
                Assert-AllowedRoot $full $root @($Data, $Store)
                $full
            })
        }
        $finishRoots = @(foreach ($relative in @(Get-Prop $project 'finishOutputRoots' @())) {
            if (!(Test-VoidAgentRelativePath -Path $relative)) { throw 'Unsafe finishOutputRoots entry.' }
            $full = ConvertTo-PlanPath (Resolve-VoidAgentContainedPath -Root $root -RelativePath $relative)
            if ($full -notin $lists.workRoots -or $full -eq (Join-Path $root '.local') -or
                $full -match '(?i)[\\/](worktrees|\.governance|\.git|sdks?|toolchains?|compilers?)([\\/]|$)') {
                throw 'finishOutputRoots must name dedicated disposable workRoots.'
            }
            $full
        })
        $limit = Get-Prop $project 'budgetBytes'
        $block = [bool](Get-Prop $project 'blockAtBudget' $false)
        if ($block -and !$limit) { throw 'blockAtBudget requires budgetBytes.' }
        [pscustomobject][ordered]@{ root = $root; workRoots = $lists.workRoots; reviewRoots = $lists.reviewRoots
            finishOutputRoots = $finishRoots; scopedPolicy = $project.PSObject.Properties.Name -contains 'finishOutputRoots'
            ledgerInstallationId = [string](Get-Prop $project 'ledgerInstallationId')
            budgetBytes = $limit; blockAtBudget = $block
            releaseBuildOutputs = [bool](Get-Prop $project 'releaseBuildOutputs' $false) }
    })
    foreach ($first in $projects) {
        foreach ($second in $projects) {
            if ($first -ne $second -and (Test-Within $first.root $second.root)) { throw "Project roots '$($second.root)' and '$($first.root)' overlap." }
        }
    }
    $workRoots = @($projects | ForEach-Object { $_.workRoots })
    $reviewRoots = @($projects | ForEach-Object { $_.reviewRoots })
    foreach ($first in $workRoots) {
        foreach ($second in $workRoots) {
            if (-not [object]::ReferenceEquals($first, $second) -and (Test-Within $first $second)) { throw "Work roots '$second' and '$first' overlap." }
        }
        foreach ($review in $reviewRoots) {
            if (Test-Within $review $first) { throw "Review root '$review' lies inside the work root '$first'." }
        }
    }
    foreach ($first in $reviewRoots) {
        foreach ($second in $reviewRoots) {
            if (-not [object]::ReferenceEquals($first, $second) -and (Test-Within $first $second)) { throw "Review roots '$second' and '$first' overlap." }
        }
    }
    $holds = @(foreach ($hold in @(Get-Prop $value 'holds' @())) { ConvertTo-AbsolutePolicyPath ([string]$hold.path) 'Hold' })
    $adopted = @(foreach ($entry in @(Get-Prop $value 'adopted' @())) {
        $path = ConvertTo-AbsolutePolicyPath ([string]$entry.path) 'Adopted entry'
        $date = ConvertTo-UtcValue $entry.date
        if ($null -eq $date) { throw "Adopted entry '$path' has an invalid date." }
        $inReview = @($reviewRoots | Where-Object { (Test-Within $path $_) -and -not $path.Equals($_, $script:Ignore) }).Count -gt 0
        $inWork = @($workRoots | Where-Object { ([IO.Path]::GetDirectoryName($path)).Equals($_, $script:Ignore) }).Count -gt 0
        if (-not ($inReview -or $inWork)) { throw "Adopted entry '$path' lies neither inside a review root nor directly in a work root." }
        foreach ($root in $workRoots) { if (Test-Within $root $path) { throw "Adopted entry '$path' contains the work root '$root'." } }
        [pscustomobject][ordered]@{ path = $path; identity = [string]$entry.identity; reason = [string]$entry.reason; date = $date }
    })
    foreach ($first in $adopted) {
        foreach ($second in $adopted) {
            if ($first -ne $second -and (Test-Within $first.path $second.path)) { throw "Adopted entries '$($second.path)' and '$($first.path)' overlap." }
        }
    }
    return [pscustomobject]@{
        Path = $Path; Hash = Get-TextHash $bytes; Mode = [string](Get-Prop $value 'mode' 'report')
        Thresholds = $thresholds; Projects = $projects; WorkRoots = $workRoots; ReviewRoots = $reviewRoots
        Holds = $holds; Adopted = $adopted
    }
}

function Get-TrackedPaths {
    # Paths tracked by the project's Git under its declared roots. Known is false when Git cannot answer.
    param($Project, [string]$TargetPath)
    $inside = Invoke-QuietGit $Project.root @('rev-parse', '--is-inside-work-tree')
    if ($inside.Code -ne 0) {
        # A non-Git project is valid. Preserve data when an actual checkout cannot be queried.
        $cursor = if ($TargetPath) { $TargetPath } else { $Project.root }
        while ($cursor) {
            if (Test-Path -LiteralPath (Join-Path $cursor '.git')) { return [pscustomobject]@{ Known = $false; Paths = @() } }
            $cursor = [IO.Path]::GetDirectoryName($cursor)
        }
        return [pscustomobject]@{ Known = $true; Paths = @() }
    }
    $relative = @(@($Project.workRoots) + @($Project.reviewRoots) | ForEach-Object { Get-RelativeText $Project.root $_ })
    if ($TargetPath) {
        $projectTree = Invoke-QuietGit $Project.root @('rev-parse','--show-toplevel')
        $outputTree = Invoke-QuietGit $TargetPath @('rev-parse','--show-toplevel')
        if ($projectTree.Code -ne 0 -or $outputTree.Code -ne 0 -or $projectTree.Output[0] -ine $outputTree.Output[0]) {
            return [pscustomobject]@{ Known = $false; Paths = @() }
        }
        $relative = @(':(literal)' + (Get-RelativeText $Project.root $TargetPath))
    }
    if ($relative.Count -eq 0) { return [pscustomobject]@{ Known = $true; Paths = @() } }
    $listing = Invoke-QuietGit $Project.root (@('-c', 'core.quotePath=false', 'ls-files', '--') + $relative)
    if ($listing.Code -ne 0) { return [pscustomobject]@{ Known = $false; Paths = @() } }
    return [pscustomobject]@{ Known = $true; Paths = @($listing.Output | Where-Object { $_ } | ForEach-Object { ConvertTo-PlanPath (Join-Path $Project.root $_) }) }
}

function New-SweepContext {
    param($Policy, $Paths, [string]$TargetPath)
    $refused = [Collections.Generic.List[string]]::new()
    foreach ($path in @([Environment]::GetFolderPath('UserProfile'), $Paths.Data, $Paths.Store)) { if ($path) { $refused.Add((ConvertTo-PlanPath $path)) } }
    $tracked = @{}
    foreach ($project in $Policy.Projects) {
        $refused.Add($project.root)
        $segments = $project.root.Split('\')
        for ($i = 0; $i -lt $segments.Count - 1; $i++) {
            if ($segments[$i] -ieq 'projects') {
                $refused.Add(($segments[0..$i] -join '\'))
                if ($i + 1 -lt $segments.Count - 1) { $refused.Add(($segments[0..($i + 1)] -join '\')) }
            }
        }
        if (!$TargetPath -or (Test-Within $TargetPath $project.root)) {
            $tracked[$project.root] = Get-TrackedPaths $project $TargetPath
        }
    }
    $context = [pscustomobject]@{
        Policy = $Policy; Paths = $Paths; Refused = $refused; Tracked = $tracked
        Now = [DateTime]::UtcNow
        Idle = [TimeSpan]::FromDays($Policy.Thresholds.idleDays)
        KeepSpan = [TimeSpan]::FromDays($Policy.Thresholds.keepDays)
        Preserving = @{}; FinalRoots = @{}
        Adoption = @{}; AdoptionStatus = [Collections.Generic.List[object]]::new()
        Excluded = [Collections.Generic.List[string]]::new()
    }
    foreach ($root in $Policy.WorkRoots) { $context.Excluded.Add($root) }
    foreach ($entry in $Policy.Adopted) {
        if ($TargetPath -and !$entry.path.Equals($TargetPath, $script:Ignore)) { continue }
        $status = 'done'; $current = $null
        if ([IO.Directory]::Exists($entry.path)) {
            $current = [VoidAgent.CleanupSweepNative]::Identity($entry.path)
            $status = if ($current -and $current -ceq $entry.identity) { 'applies' } else { 'mismatch' }
            if ($status -ceq 'applies' -and [IO.File]::Exists((Join-Path $entry.path $script:RecordName))) { $status = 'has_record' }
        }
        $context.AdoptionStatus.Add([pscustomobject][ordered]@{ path = $entry.path; identity = $entry.identity; currentIdentity = $current; status = $status })
        if ($status -ceq 'applies') { $context.Adoption[$entry.path] = $entry; $context.Excluded.Add($entry.path) }
    }
    return $context
}

function Test-AttributePreservingDelete {
    param($Context, [string]$Path)
    $volume = [IO.Path]::GetPathRoot($Path)
    if (-not $Context.Preserving.ContainsKey($volume)) {
        $supported = $false
        try { $supported = [Environment]::OSVersion.Version.Build -ge 17763 -and ([IO.DriveInfo]::new($volume)).DriveFormat -ieq 'NTFS' } catch { }
        $Context.Preserving[$volume] = $supported
    }
    return $Context.Preserving[$volume]
}

function Read-CoordinationFile {
    param([string]$Path)
    if (-not [IO.File]::Exists($Path)) { return $null }
    $written = [IO.File]::GetLastWriteTimeUtc($Path)
    if ([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) {
        return [pscustomobject]@{Path=$Path; Value=$null; Problem='linked metadata'; Written=$written}
    }
    try { return [pscustomobject]@{ Path = $Path; Value = (Read-VoidAgentJsonFile -Path $Path).Value; Problem = $null; Written = $written } }
    catch { return [pscustomobject]@{ Path = $Path; Value = $null; Problem = $_.Exception.Message; Written = $written } }
}

function Get-RecordProblem {
    param($File)
    if ($null -eq $File.Value) { return $File.Problem }
    $value = $File.Value
    foreach ($name in @('by', 'task', 'purpose')) {
        if ([string]::IsNullOrWhiteSpace([string](Get-Prop $value $name))) { return "missing $name" }
    }
    if ($null -eq (ConvertTo-UtcValue (Get-Prop $value 'createdAt'))) { return 'invalid createdAt' }
    $state = [string](Get-Prop $value 'state')
    if ($state -cnotin @('open', 'closed')) { return 'invalid state' }
    if ($value.PSObject.Properties['retainedOutcome'] -and
        ($value.retainedOutcome -cnotin 'failed','cancelled' -or !(ConvertTo-UtcValue (Get-Prop $value 'reviewAt')))) {
        return 'invalid retention outcome'
    }
    if ($state -ceq 'closed') {
        if ($null -eq (ConvertTo-UtcValue (Get-Prop $value 'closedAt'))) { return 'invalid closedAt' }
        if ([string](Get-Prop $value 'outcome') -cnotin $script:Outcomes) { return 'invalid outcome' }
    }
    return $null
}

function Get-KeepState {
    param($Context, [string]$Path, [bool]$Nested)
    $file = Read-CoordinationFile $Path
    $limit = $file.Written + $Context.KeepSpan
    $state = [ordered]@{ path = $Path; nested = $Nested; valid = $false; by = $null; reason = $null; until = $limit.ToString('o'); active = ($Context.Now -lt $limit) }
    $value = $file.Value
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string](Get-Prop $value 'reason'))) { return [pscustomobject]$state }
    $state.valid = $true
    $state.by = [string](Get-Prop $value 'by')
    $state.reason = [string](Get-Prop $value 'reason')
    $untilText = Get-Prop $value 'until'
    $end = $limit
    if ($null -ne $untilText) {
        if ([string]$untilText -ceq 'permanent') { $end = [DateTime]::MaxValue }
        else {
            $parsed = ConvertTo-UtcValue $untilText
            if ($null -eq $parsed) { $state.valid = $false; return [pscustomobject]$state }
            if ($parsed.TimeOfDay -eq [TimeSpan]::Zero) { $parsed = $parsed.AddDays(1) }
            $end = $parsed
        }
    }
    # An agent's marker never outlasts keepDays, whatever it says.
    if ($state.by -cne 'owner' -and $end -gt $limit) { $end = $limit }
    $state.until = $(if ($end -eq [DateTime]::MaxValue) { 'permanent' } else { $end.ToString('o') })
    $state.active = $Context.Now -lt $end
    return [pscustomobject]$state
}

function Get-NestedRepositoryState {
    param([string]$GitEntry)
    $repository = [IO.Path]::GetDirectoryName($GitEntry)
    $status = Invoke-QuietGit $repository @('--no-optional-locks', 'status', '--porcelain')
    $ahead = Invoke-QuietGit $repository @('rev-list', '--count', '@{u}..HEAD')
    return [ordered]@{
        path = $repository
        dirty = $(if ($status.Code -eq 0) { @($status.Output | Where-Object { $_ }).Count -gt 0 } else { $null })
        ahead = $(if ($ahead.Code -eq 0) { [int]$ahead.Output[0] } else { $null })
    }
}

function Find-ItemHold($Path, $Holds) {
    foreach ($hold in $Holds) {
        if ((Test-Within $Path $hold) -or (Test-Within $hold $Path)) { return $hold }
    }
}

function Get-SweepItem {
    param($Context, [string]$Path, [string]$Kind, $Project, [string]$Root, $Adoption, [switch]$Recovery, [string]$OutputId)
    $item = [ordered]@{
        path = $Path; kind = $Kind; root = $Root; identity = $null; verdict = $null
        reasons = [Collections.Generic.List[string]]::new(); interrupted = $false
        responsible = $null; task = $null; purpose = $null; state = $null; closedAt = $null; outcome = $null
        adoptedAt = $(if ($Adoption) { $Adoption.date.ToString('o') } else { $null })
        lastActivity = $null; fileCount = 0L; directoryCount = 0L; logicalBytes = 0L; reclaimableBytes = 0L
        keep = @(); uses = @(); claim = $null; nestedRepositories = @()
        project = $Project.root; category = $null; campaign = $null; artifactId = $null; dependencies = @()
        retentionStatus = 'protected'; eligibleAt = $null; reviewAt = $null; fixtureKey = $null
        finishEligible = $null; finishReasons = @(); outputId = $null; partial = $true
    }
    $done = { param($verdict, $reason) $item.verdict = $verdict; if ($reason) { $item.reasons.Add($reason) }; return [pscustomobject]$item }

    $hold = Find-ItemHold $Path $Context.Policy.Holds
    if ($hold) { return (& $done 'held' "hold: $hold") }
    if ([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) { return (& $done 'guarded' 'reparse_point') }
    $item.identity = [VoidAgent.CleanupSweepNative]::Identity($Path)
    if (-not $item.identity) { return (& $done 'guarded' 'path_unresolved') }

    $excluded = [string[]]@($Context.Excluded | Where-Object { -not $_.Equals($Path, $script:Ignore) -and (Test-Within $_ $Path) })
    $scan = [VoidAgent.CleanupSweepNative]::Scan($Path, $excluded, $true)
    $item.partial = [bool]($scan.Errors.Count -or $scan.ReparsePoints.Count -or $scan.GitEntries.Count)
    $item.fileCount = $scan.Files; $item.directoryCount = $scan.Directories; $item.logicalBytes = $scan.Bytes
    $lastActivity = if ($scan.NewestActivity -gt [DateTime]::MinValue) { [DateTime]::SpecifyKind($scan.NewestActivity, [DateTimeKind]::Utc) } else { $null }
    if ($lastActivity) { $item.lastActivity = $lastActivity.ToString('o') }
    $complete = @{}
    foreach ($link in $scan.MultiLinks) {
        if (-not $complete.ContainsKey($link.Identity)) { $complete[$link.Identity] = [pscustomobject]@{ Links = $link.Links; Count = 0; Length = $link.Length } }
        $complete[$link.Identity].Count++
    }
    $item.reclaimableBytes = $scan.SingleLinkBytes + (Get-Sum @($complete.Values | Where-Object { $_.Count -ge $_.Links }) 'Length')

    $claim = Read-CoordinationFile (Join-Path $Path $script:ClaimName)
    if ($claim) {
        $item.claim = [ordered]@{
            valid = $null -ne $claim.Value
            sweepId = [string](Get-Prop $claim.Value 'sweepId'); path = [string](Get-Prop $claim.Value 'path')
            identity = [string](Get-Prop $claim.Value 'identity'); createdAt = [string](Get-Prop $claim.Value 'createdAt')
            outputId = [string](Get-Prop $claim.Value 'outputId')
        }
        $item.reasons.Add('unfinished_deletion')
    }
    $record = $null; $recordProblem = $null
    if ($Kind -cne 'review') {
        $record = Read-CoordinationFile (Join-Path $Path $script:RecordName)
        if ($record) {
            $recordProblem = Get-RecordProblem $record
            if (-not $recordProblem) {
                $item.responsible = [string]$record.Value.by; $item.task = [string]$record.Value.task
                $item.purpose = [string]$record.Value.purpose; $item.state = [string]$record.Value.state
                foreach ($field in 'category','campaign','fixtureKey','artifactId','outputId') {
                    $item[$field] = Get-Prop $record.Value $field
                }
                $item.dependencies = @(Get-Prop $record.Value 'dependencies' @())
                if (Get-Prop $record.Value 'retainedOutcome') {
                    $item.outcome = $record.Value.retainedOutcome
                    $item.reviewAt = (ConvertTo-UtcValue $record.Value.reviewAt).ToString('o')
                    $item.reasons.Add('failure_review')
                }
                if ($item.state -ceq 'closed') {
                    $item.closedAt = (ConvertTo-UtcValue $record.Value.closedAt).ToString('o'); $item.outcome = [string]$record.Value.outcome
                }
            }
        }
    }
    $item.keep = @(foreach ($marker in $scan.KeepMarkers) {
        Get-KeepState $Context $marker (-not ([IO.Path]::GetDirectoryName($marker)).Equals($Path, $script:Ignore))
    })
    $item.uses = @(foreach ($usePath in [IO.Directory]::GetFiles($Path, 'vaw-use-*.json')) {
        $use = Read-CoordinationFile $usePath
        [ordered]@{
            file = $usePath; by = [string](Get-Prop $use.Value 'by'); task = [string](Get-Prop $use.Value 'task')
            since = [string](Get-Prop $use.Value 'since'); ageDays = [Math]::Round(($Context.Now - $use.Written).TotalDays, 1)
        }
    })
    $item.nestedRepositories = @(foreach ($entry in $scan.GitEntries) { Get-NestedRepositoryState $entry })

    # Verdicts, in the contract's order.
    if (@($item.keep | Where-Object { $_.active }).Count -gt 0) {
        foreach ($marker in $item.keep) {
            if (-not $marker.valid) { $item.reasons.Add("invalid keep marker: $($marker.path)") }
            if ($marker.nested) { $item.reasons.Add("nested keep marker: $($marker.path)") }
        }
        return (& $done 'kept' 'keep_active')
    }
    $open = $record -and -not $recordProblem -and $item.state -ceq 'open'
    if ($OutputId) {
        if ($record -and (!$open -or (Get-Prop $record.Value 'outputId') -cne $OutputId -or
            (Get-Prop $record.Value 'folderIdentity') -cne $item.identity)) {
            return (& $done 'guarded' 'output_record_mismatch')
        }
        $open = $false
    }
    if ($open -or $item.uses.Count -gt 0) {
        if ($open) {
            $created = ConvertTo-UtcValue $record.Value.createdAt
            $since = if ($lastActivity -and $lastActivity -gt $created) { $lastActivity } else { $created }
            $item.interrupted = ($Context.Now - $since) -ge $Context.Idle
        }
        if ($item.uses.Count -gt 0) { return (& $done 'in-use' 'declared_use') }
        if (!$item.outputId) { return (& $done 'in-use' 'record_open') }
    }
    if ($Kind -ceq 'work') {
        if ($recordProblem) { return (& $done 'unregistered' "record_invalid: $recordProblem") }
        if (-not $record -and -not $Recovery) { return (& $done 'unregistered' 'record_missing') }
    }
    if ($Kind -ceq 'review') { return (& $done 'review' $null) }

    $guards = [Collections.Generic.List[string]]::new()
    if ($record -and (Get-Prop $record.Value 'closurePending')) { $guards.Add('ledger_acknowledgement_pending') }
    if ($item.category -and $item.category -cnotin 'Temporary','Intermediate','Incremental') { $guards.Add('protected_category') }
    if ($item.outcome -in 'failed','cancelled') { $guards.Add('failure_review') }
    if ($scan.ProtectedEntries.Count) { $guards.Add('protected_entry') }
    if ($record -and $item.artifactId -and ((Get-Prop $record.Value 'folderIdentity') -cne $item.identity -or
        (Get-Prop $record.Value 'registeredPath') -ine $Path)) { $guards.Add('registration_mismatch') }
    if ($Path -match '(?i)[\\/](worktrees|\.governance|sdks?|toolchains?|compilers?)([\\/]|$)') { $guards.Add('protected_location') }
    if ($scan.GitEntries.Count -gt 0) { $guards.Add('git_repository') }
    $tracked = $Context.Tracked[$Project.root]
    if (-not $tracked.Known) { $guards.Add('git_unavailable') }
    elseif (@($tracked.Paths | Where-Object { Test-Within $_ $Path }).Count -gt 0) { $guards.Add('git_tracked') }
    if ($scan.ReparsePoints.Count -gt 0) { $guards.Add('reparse_point') }
    if ($scan.Errors.Count -gt 0) { $guards.Add("unreadable: $($scan.Errors[0])") }
    $final = Get-FinalPath $Path
    if (-not $Context.FinalRoots.ContainsKey($Root)) { $Context.FinalRoots[$Root] = Get-FinalPath $Root }
    $finalRoot = $Context.FinalRoots[$Root]
    if (-not $final -or -not $finalRoot) { $guards.Add('path_unresolved') }
    elseif (-not (Test-Within $final $finalRoot) -or $final.Equals($finalRoot, $script:Ignore)) { $guards.Add('outside_root') }
    foreach ($candidate in @($Path, $final) | Where-Object { $_ }) {
        $hit = Test-RefusedTarget $candidate $Context.Refused
        if ($hit) { $guards.Add("refused_target: $hit"); break }
    }
    if ($scan.MultiLinks.Count -gt 0 -and -not (Test-AttributePreservingDelete $Context $Path)) { $guards.Add('shared_link') }
    foreach ($guard in $guards) { if (!$item.reasons.Contains($guard)) { $item.reasons.Add($guard) } }
    # Keep the ordinary verdict while sharing this scan with the finish preview.
    if ($open) { return (& $done 'in-use' 'record_open') }
    if ($guards.Count) { return (& $done 'guarded' $null) }

    if (-not $Recovery -and !$OutputId) {
        $since = if ($Kind -ceq 'adopted') { $Adoption.date } elseif ($item.closedAt) { ConvertTo-UtcValue $item.closedAt } else { $null }
        $activity = if ($lastActivity -and $lastActivity -gt $since) { $lastActivity } else { $since }
        if ($activity) { $item.eligibleAt = ($activity + $Context.Idle).ToString('o') }
        if ($since -and ($Context.Now - $since) -lt $Context.Idle) {
            return (& $done 'active' $(if ($Kind -ceq 'adopted') { 'adopted_recently' } else { 'closed_recently' }))
        }
        if ($lastActivity -and ($Context.Now - $lastActivity) -lt $Context.Idle) { return (& $done 'active' 'recent_activity') }
    }
    return (& $done 'expire' $null)
}

function Get-FolderBytes {
    param([string]$Path, [string[]]$Excluded)
    return [long]([VoidAgent.CleanupSweepNative]::Scan($Path, $Excluded, $false)).Bytes
}

function Get-SweepReport {
    param($Context, [string]$Kind)
    $policy = $Context.Policy
    $items = [Collections.Generic.List[object]]::new()
    $loose = [Collections.Generic.List[object]]::new()
    $scanned = [Collections.Generic.List[string]]::new()
    $missing = [Collections.Generic.List[string]]::new()
    $uncovered = [Collections.Generic.List[object]]::new()
    foreach ($project in $policy.Projects) {
        foreach ($root in $project.workRoots) {
            if (Find-Hold $root $policy.Holds) { continue }
            Assert-OutputPath $root
            if (-not [IO.Directory]::Exists($root)) { $missing.Add($root); continue }
            $scanned.Add($root)
            foreach ($entry in [IO.DirectoryInfo]::new($root).EnumerateFileSystemInfos()) {
                $path = ConvertTo-PlanPath $entry.FullName
                if (-not ($entry.Attributes -band [IO.FileAttributes]::Directory)) {
                    $linked = [bool]($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)
                    $loose.Add([ordered]@{ path = $path; bytes = $(if ($linked) {0L} else {([IO.FileInfo]$entry).Length}); partial=$linked }); continue
                }
                $adoption = if ($Context.Adoption.ContainsKey($path)) { $Context.Adoption[$path] } else { $null }
                $items.Add((Get-SweepItem $Context $path $(if ($adoption) { 'adopted' } else { 'work' }) $project $root $adoption))
            }
        }
        foreach ($root in $project.reviewRoots) {
            if (Find-Hold $root $policy.Holds) { continue }
            Assert-OutputPath $root
            if (-not [IO.Directory]::Exists($root)) { $missing.Add($root); continue }
            $scanned.Add($root)
            foreach ($entry in [IO.DirectoryInfo]::new($root).EnumerateDirectories()) {
                $path = ConvertTo-PlanPath $entry.FullName
                if (@($policy.WorkRoots | Where-Object { $_.Equals($path, $script:Ignore) }).Count -gt 0) { continue }
                $adoption = if ($Context.Adoption.ContainsKey($path)) { $Context.Adoption[$path] } else { $null }
                $items.Add((Get-SweepItem $Context $path $(if ($adoption) { 'adopted' } else { 'review' }) $project $root $adoption))
            }
            foreach ($path in @($Context.Adoption.Keys)) {
                $parent = [IO.Path]::GetDirectoryName($path)
                if ((Test-Within $path $root) -and -not $parent.Equals($root, $script:Ignore)) {
                    $items.Add((Get-SweepItem $Context $path 'adopted' $project $root $Context.Adoption[$path]))
                }
            }
        }
        $local = Join-Path $project.root '.local'
        $roots = @(@($project.workRoots) + @($project.reviewRoots))
        if (!(Find-Hold $local $policy.Holds) -and [IO.Directory]::Exists($local) -and
            !([IO.File]::GetAttributes($local) -band [IO.FileAttributes]::ReparsePoint) -and
            @($roots | Where-Object { Test-Within $local $_ }).Count -eq 0) {
            $bytes = 0L
            foreach ($entry in [IO.DirectoryInfo]::new($local).EnumerateFileSystemInfos()) {
                $path = ConvertTo-PlanPath $entry.FullName
                if (@($roots | Where-Object { Test-Within $path $_ }).Count -gt 0) { continue }
                if (Find-Hold $path $policy.Holds) { continue }
                if (-not ($entry.Attributes -band [IO.FileAttributes]::Directory)) { $bytes += ([IO.FileInfo]$entry).Length; continue }
                if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                $inner = [string[]]@(@($roots) + @($policy.Holds) | Where-Object { Test-Within $_ $path })
                $bytes += Get-FolderBytes $path $inner
            }
            $uncovered.Add([ordered]@{ project = $project.root; bytes = $bytes })
        }
    }

    Set-RetentionDetails $Context $items
    $verdicts = @('held', 'kept', 'in-use', 'unregistered', 'review', 'guarded', 'active', 'expire')
    $totals = [ordered]@{}
    foreach ($verdict in $verdicts) {
        $group = @($items | Where-Object { $_.verdict -ceq $verdict })
        $totals[$verdict] = [ordered]@{ count = $group.Count; bytes = (Get-Sum $group 'logicalBytes') }
    }
    $guardedByReason = [ordered]@{}
    foreach ($item in @($items | Where-Object { $_.verdict -ceq 'guarded' })) {
        foreach ($reason in $item.reasons) {
            $key = ($reason -split ':')[0]
            $guardedByReason[$key] = 1 + [int]$guardedByReason[$key]
        }
    }
    $totals['guardedByReason'] = $guardedByReason
    $totals['reclaimableExpireBytes'] = Get-Sum @($items | Where-Object { $_.retentionStatus -ceq 'eligible' }) 'reclaimableBytes'
    $newReview = @($items | Where-Object { $_.kind -ceq 'review' -and $_.verdict -cne 'held' -and ($Context.Now - [IO.Directory]::GetCreationTimeUtc($_.path)) -lt $Context.Idle } | ForEach-Object { $_.path })

    $version = [string](Read-VoidAgentVersion -Path (Join-Path $script:InfrastructureRoot 'version.json') `
        -SchemaPath (Join-Path $script:InfrastructureRoot 'schemas\platform\version.schema.json')).version
    return [pscustomobject][ordered]@{
        schemaVersion = 2; contractId = $script:ContractId2; kind = $Kind; mode = $policy.Mode
        policyPath = $policy.Path; policyHash = $policy.Hash; platformVersion = $version
        generatedAt = $Context.Now.ToString('o'); thresholds = $policy.Thresholds
        items = @($items | ForEach-Object { $_.reasons = @($_.reasons); $_ })
        adoptedEntries = @($Context.AdoptionStatus)
        totals = $totals
        budgets = @(foreach ($project in $policy.Projects) { Get-ProjectBudget $project $policy.Holds $items $loose })
        sweepDeletionSuspended = $true
        leaks = [ordered]@{ uncoveredLocal = @($uncovered); newReviewItems = $newReview; looseFiles = @($loose) }
        coverage = [ordered]@{ rootsScanned = @($scanned); rootsMissing = @($missing) }
    }
}

function Get-VoidAgentCleanupReport {
    [CmdletBinding()]
    param([string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot)
    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) { throw 'Workspace cleanup is implemented for Windows only.' }
    $paths = Get-CleanupPaths $PolicyPath $StoreRoot $DataRoot
    $policy = Read-CleanupPolicy2 $paths.Policy $paths.Data $paths.Store
    return Get-SweepReport (New-SweepContext $policy $paths) 'plan'
}

function Write-NewJsonFile {
    # Creates a file that must not exist yet, so two writers can never both succeed.
    param([string]$Path, $Value)
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($Value | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
    $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}

function Complete-ItemRemoval {
    param([string]$Path, [string]$Identity, $Context)
    Assert-OutputPath $Path
    if (!$Identity -or [VoidAgent.CleanupSweepNative]::Identity($Path) -cne $Identity) { throw 'Directory identity changed after claim.' }
    $failure = [VoidAgent.CleanupSweepNative]::DeleteContent($Path)
    if ($failure) { return [pscustomobject]@{ outcome = 'stopped'; reason = "delete_failed: $failure" } }
    # A use file, or a marker that keeps, may have appeared since the recheck. The sweep never deletes either.
    $uses = @([IO.Directory]::GetFiles($Path, 'vaw-use-*.json'))
    if ($uses.Count -gt 0) { return [pscustomobject]@{ outcome = 'stopped'; reason = "late_use: $($uses[0])" } }
    $marker = Join-Path $Path $script:KeepName
    if ([IO.File]::Exists($marker) -and (Get-KeepState $Context $marker $false).active) {
        return [pscustomobject]@{ outcome = 'stopped'; reason = "late_keep: $marker" }
    }
    foreach ($name in @($script:KeepName, $script:RecordName, $script:ClaimName)) {
        $file = Join-Path $Path $name
        if ([IO.File]::Exists($file)) {
            $code = [VoidAgent.CleanupSweepNative]::DeleteEntry($file)
            if ($code -ne 0) { return [pscustomobject]@{ outcome = 'stopped'; reason = "delete_failed: ${file}: Win32 error $code" } }
        }
    }
    $code = [VoidAgent.CleanupSweepNative]::DeleteEntry($Path)
    if ($code -ne 0) { return [pscustomobject]@{ outcome = 'stopped'; reason = "delete_failed: ${Path}: Win32 error $code" } }
    return [pscustomobject]@{ outcome = 'removed'; reason = $null }
}

function Invoke-VoidAgentCleanupSweep {
    [CmdletBinding()]
    param([string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot)
    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) { throw 'Workspace cleanup is implemented for Windows only.' }
    $paths = Get-CleanupPaths $PolicyPath $StoreRoot $DataRoot
    $policy = Read-CleanupPolicy2 $paths.Policy $paths.Data $paths.Store
    if ($policy.Mode -ceq 'delete') { throw 'VAW stabilization hold: use cleanup plan to inspect deletion candidates.' }
    $report = Get-SweepReport (New-SweepContext $policy $paths) 'sweep'
    foreach ($item in $report.items) { $item | Add-Member -NotePropertyName sweepOutcome -NotePropertyValue 'reported' }
    $report | Add-Member -NotePropertyName receiptPath -NotePropertyValue $null
    return $report
}

function New-VoidAgentCleanupItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$WorkRoot,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$By,
        [Parameter(Mandatory = $true)][string]$Task,
        [Parameter(Mandatory = $true)][string]$Purpose,
        [string]$AttemptId, [string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot,
        [ValidateSet('build','publish')][string]$OutputKind, [string]$FinalPath, [switch]$TemporaryOnly,
        [ValidateSet('Temporary','Intermediate','Incremental','Evidence','Recovery','Persistent')][string]$Category,
        [string]$Campaign, [string]$FixtureKey, [string[]]$Dependencies = @()
    )
    $ErrorActionPreference = 'Stop'
    $paths = Get-CleanupPaths $PolicyPath $StoreRoot $DataRoot
    $policy = Read-CleanupPolicy2 $paths.Policy $paths.Data $paths.Store
    $root = ConvertTo-PlanPath $WorkRoot
    if (@($policy.WorkRoots | Where-Object { $_.Equals($root, $script:Ignore) }).Count -eq 0) { throw "'$root' is not a declared work root." }
    if ($Name -cnotmatch $script:ItemNamePattern -or $Name.StartsWith('vaw-', $script:Ignore)) { throw "Invalid item name '$Name'." }
    foreach ($text in @($By, $Task, $Purpose)) { if ([string]::IsNullOrWhiteSpace($text)) { throw 'By, Task and Purpose must not be empty.' } }
    $path = Join-Path $root $Name
    if (Test-Path -LiteralPath $path) { throw "Item '$path' already exists." }
    if (Find-ItemHold $path $policy.Holds) { throw "Item '$path' conflicts with a hold." }
    $project = $policy.Projects | Where-Object { $_.workRoots -contains $root }
    Assert-OutputPath $path
    if ($Name.EndsWith('.')) { throw 'Use a literal Windows folder name.' }
    if (!$Category) { $Category = if ($FinalPath) { 'Intermediate' } else { 'Temporary' } }
    $category = @('Temporary','Intermediate','Incremental','Evidence','Recovery','Persistent') -eq $Category | Select-Object -First 1
    if (($Category -eq 'Incremental') -ne (![string]::IsNullOrWhiteSpace($FixtureKey))) { throw 'Only Incremental items require a FixtureKey.' }
    if ($Category -in 'Evidence','Recovery','Persistent' -and $path -match '[\\/]\.local([\\/]|$)') { throw 'Durable material cannot be registered inside .local.' }
    foreach ($id in $Dependencies) { if ($id -cnotmatch '^[a-f0-9]{32}$') { throw 'Dependencies must be artifact IDs.' } }
    if ($project.blockAtBudget -and $Category -in 'Temporary','Intermediate','Incremental' -and (Get-ProjectBudget $project $policy.Holds).blockNew) {
        throw 'Project storage budget exhausted or incomplete. Review the retention report before creating disposable work.'
    }
    if (($FinalPath -or $TemporaryOnly) -and !$OutputKind) { throw 'FinalPath and TemporaryOnly require OutputKind.' }
    if ($OutputKind) {
        if (!$project.releaseBuildOutputs) { throw 'This project has not selected releaseBuildOutputs.' }
        if ($TemporaryOnly -and ($OutputKind -ne 'build' -or $FinalPath)) { throw 'TemporaryOnly is for a build without a final package.' }
        if (!$TemporaryOnly -and !$FinalPath) { throw 'Supply the durable FinalPath, or explicitly select TemporaryOnly for a build check.' }
        if ($Category -cne $(if ($TemporaryOnly) { 'Temporary' } else { 'Intermediate' })) { throw 'Output category conflicts with its declared delivery.' }
        if ($FinalPath) {
            $FinalPath = ConvertTo-PlanPath $FinalPath
            Assert-PackageDestination $FinalPath $policy $paths
        }
    }
    # Directory.Move claims the requested name atomically, including against non-VAW creators.
    $pending = Join-Path $root ('vaw-new-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($pending)
    try { [IO.Directory]::Move($pending,$path) }
    finally { if ([IO.Directory]::Exists($pending)) { [IO.Directory]::Delete($pending) } }
    $record = [ordered]@{ by = $By; task = $Task; purpose = $Purpose; createdAt = [DateTime]::UtcNow.ToString('o'); state = 'open'
        artifactId=[guid]::NewGuid().ToString('N'); registeredPath=$path; registeredProject=$project.root; category=$Category; fixtureKey=$FixtureKey
        folderIdentity=[VoidAgent.CleanupSweepNative]::Identity($path); campaign=$Campaign; dependencies=@($Dependencies)
        ledgerInstallationId=$project.ledgerInstallationId }
    if (!$record.folderIdentity) { throw 'Cannot identify the newly created output directory.' }
    if ($AttemptId) { $record['attemptId'] = $AttemptId }
    if ($OutputKind) {
        $record.outputKind = $OutputKind
        $record.temporaryOnly = [bool]$TemporaryOnly
        $record.outputId = $record.artifactId
        $record.finishAuthority = if ($root -in $project.finishOutputRoots) { 'root' }
            elseif (!$project.scopedPolicy -and $policy.Mode -ceq 'delete') { 'legacy' } else { 'none' }
        $record.finalPath = $FinalPath
        $record.finalExisted = [bool]($FinalPath -and (Test-Path -LiteralPath $FinalPath))
    }
    try {
        Write-ArtifactLedger $project ([pscustomobject]$record) 'registered' @{retention=$policy.Thresholds}
        Write-NewJsonFile (Join-Path $path $script:RecordName) $record
    }
    catch {
        if ([VoidAgent.CleanupSweepNative]::Identity($path) -ceq $record.folderIdentity -and
            @([IO.Directory]::GetFileSystemEntries($path)).Count -eq 0) { [IO.Directory]::Delete($path) }
        throw "The record for '$path' could not be written: $($_.Exception.Message)"
    }
    return [pscustomobject]@{ status = 'created'; path = $path; record = $record }
}

function Close-VoidAgentCleanupItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][ValidateSet('succeeded', 'failed', 'cancelled')][string]$Outcome,
        [string]$ClosedBy, [string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot
    )
    $ErrorActionPreference = 'Stop'
    $item = ConvertTo-PlanPath $Path
    Assert-OutputPath $item
    if (Test-Path -LiteralPath (Join-Path $item $script:ClaimName)) { throw 'Cannot close a claimed item.' }
    $file = Read-CoordinationFile (Join-Path $item $script:RecordName)
    if (-not $file) { throw "'$item' has no item record." }
    $problem = Get-RecordProblem $file
    if ($problem) { throw "The record of '$item' is invalid: $problem." }
    $replay = (Get-Prop $file.Value 'closurePending') -and $file.Value.state -ceq 'closed' -and
        $file.Value.outcome -ceq $Outcome -and (Get-Prop $file.Value 'ledgerInstallationId')
    if (!$replay -and [string]$file.Value.state -cne 'open') { throw "'$item' is already closed; closing is one-way." }
    if ((Get-Prop $file.Value 'retainedOutcome') -and $file.Value.retainedOutcome -cne $Outcome) {
        throw 'Close the retained item with its original failure or cancellation outcome.'
    }
    $record = [ordered]@{}
    foreach ($property in $file.Value.PSObject.Properties) {
        $record[$property.Name] = $(if ($property.Value -is [DateTime]) { (ConvertTo-UtcValue $property.Value).ToString('o') } else { $property.Value })
    }
    $project = Get-ArtifactOwner $file $item $PolicyPath $StoreRoot $DataRoot
    if (!$replay) {
        $record['state'] = 'closed'
        $record['closedAt'] = [DateTime]::UtcNow.ToString('o')
        $record['outcome'] = $Outcome
        if ($ClosedBy) { $record['closedBy'] = $ClosedBy }
        if ($project) { $record['closurePending'] = $true }
        Write-VoidAgentJsonFile -Path $file.Path -Value $record -WhatIf:$false | Out-Null
    }
    if ($project) {
        Write-ArtifactLedger $project ([pscustomobject]$record) 'closed' @{outcome=$Outcome;occurredAt=$record.closedAt}
        $record.Remove('closurePending')
        Write-VoidAgentJsonFile -Path $file.Path -Value $record -WhatIf:$false | Out-Null
    }
    return [pscustomobject]@{ status = 'closed'; path = $item; record = $record }
}

function Add-VoidAgentCleanupUse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$By,
        [Parameter(Mandatory = $true)][string]$Task,
        [Parameter(Mandatory = $true)][string]$Purpose, [string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot
    )
    $ErrorActionPreference = 'Stop'
    $item = ConvertTo-PlanPath $Path
    Assert-OutputPath $item
    if (-not [IO.Directory]::Exists($item)) { throw "Item '$item' does not exist." }
    if ([IO.File]::Exists((Join-Path $item $script:ClaimName))) {
        return [pscustomobject]@{ status = 'unavailable'; path = $item; message = 'A deletion claim exists; the item is being removed.' }
    }
    $id = [Guid]::NewGuid().ToString('N')
    $usePath = Join-Path $item "vaw-use-$id.json"
    Write-NewJsonFile $usePath ([ordered]@{ by = $By; task = $Task; purpose = $Purpose; since = [DateTime]::UtcNow.ToString('o') })
    # Check again after registration. A later claimant will see this use.
    if ([IO.File]::Exists((Join-Path $item $script:ClaimName))) {
        [IO.File]::Delete($usePath)
        return [pscustomobject]@{ status = 'unavailable'; path = $item; message = 'A deletion claim exists; the item is being removed.' }
    }
    try {
        $file = Read-CoordinationFile (Join-Path $item $script:RecordName)
        $project = Get-ArtifactOwner $file $item $PolicyPath $StoreRoot $DataRoot
        if ($project) { Write-ArtifactLedger $project $file.Value 'used' @{operationId=$id;uses=@(@{by=$By;task=$Task;purpose=$Purpose})} }
    } catch { [IO.File]::Delete($usePath); throw }
    return [pscustomobject]@{ status = 'declared'; path = $item; useId = $id; file = $usePath }
}

function Remove-VoidAgentCleanupUse {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$UseId,
        [string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot)
    $ErrorActionPreference = 'Stop'
    if ($UseId -cnotmatch '^[0-9a-f]{32}$') { throw "Invalid use ID '$UseId'." }
    $usePath = Join-Path (ConvertTo-PlanPath $Path) "vaw-use-$UseId.json"
    if (-not [IO.File]::Exists($usePath)) { throw "Use file '$usePath' does not exist." }
    $item = ConvertTo-PlanPath $Path
    Assert-OutputPath $usePath
    $file = Read-CoordinationFile (Join-Path $item $script:RecordName)
    $project = Get-ArtifactOwner $file $item $PolicyPath $StoreRoot $DataRoot
    if ($project) { Write-ArtifactLedger $project $file.Value 'released' @{operationId=$UseId} }
    [IO.File]::Delete($usePath)
    return [pscustomobject]@{ status = 'released'; file = $usePath }
}

function Get-VoidAgentCleanupIdentity {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $folder = ConvertTo-PlanPath $Path
    if (-not [IO.Directory]::Exists($folder)) { throw "Folder '$folder' does not exist." }
    return [pscustomobject]@{ path = $folder; identity = [VoidAgent.CleanupSweepNative]::Identity($folder) }
}
