#Requires -Version 7.3

# A directory lease prevents renames while a pathname is in use. Open the
# final component without following it, including dangling junctions. Use the
# volume and 128-bit file ID so an identical replacement is still a conflict.
if ($IsWindows -and -not ('VoidAgent.CompositionLease' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32.SafeHandles;
namespace VoidAgent {
    public sealed class CompositionLease : IDisposable {
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security,
            int disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool CreateDirectoryW(string path, IntPtr security);
        [DllImport("kernel32.dll", SetLastError=true)]
        static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, byte[] data, int size);
        [DllImport("kernel32.dll", SetLastError=true)]
        static extern bool SetFileInformationByHandle(SafeFileHandle file, int kind, byte[] data, int size);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern uint GetFinalPathNameByHandleW(SafeFileHandle file, StringBuilder path, int length, int flags);
        static byte[] ReadInfo(SafeFileHandle handle, int kind, int size) {
            var bytes = new byte[size];
            if (!GetFileInformationByHandleEx(handle, kind, bytes, size))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return bytes;
        }
        public static void CreateDirectory(string path) {
            if (!CreateDirectoryW(@"\\?\" + path, IntPtr.Zero))
                throw new IOException("Cannot reserve directory " + path, new Win32Exception(Marshal.GetLastWin32Error()));
        }
        SafeFileHandle handle;
        FileStream reader;
        public string Id { get; private set; }
        public long Length { get; private set; }
        public string Stamp { get; private set; }
        public byte[] ReadBytes() {
            reader.Position = 0;
            byte[] data = new byte[Length];
            reader.ReadExactly(data);
            return data;
        }
        public static void DeleteEmptyDirectory(string path, string expectedId) {
            // Reopen for DELETE and compare on that exact handle. Disposition
            // fails if another owner added children or still holds the folder.
            using (var dir = Open(path, true, 0, true)) {
                if (dir == null || dir.Id != expectedId) throw new IOException("Changed directory " + path);
                if (!SetFileInformationByHandle(dir.handle, 4, new byte[]{1}, 1)) // FileDispositionInfo
                    throw new IOException("Cannot remove directory " + path, new Win32Exception(Marshal.GetLastWin32Error()));
            }
        }
        public static CompositionLease Open(string path, bool directory, long limit) {
            return Open(path, directory, limit, false);
        }
        static CompositionLease Open(string path, bool directory, long limit, bool delete) {
            // FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS.
            // File reads deny writers but allow atomic rename/replacement.
            string full = @"\\?\" + path;
            uint access = directory ? 0x80u : 0x80000000u;
            var file = CreateFileW(full, delete ? access | 0x10000u : access, directory ? 3u : 5u,
                IntPtr.Zero, 3, 0x02200000, IntPtr.Zero);
            if (file.IsInvalid) {
                int code = Marshal.GetLastWin32Error();
                file.Dispose();
                if (code == 2 || code == 3) return null;
                throw new IOException("Cannot inspect " + path, new Win32Exception(code));
            }
            var lease = new CompositionLease { handle = file };
            try {
                var name = new StringBuilder(full.Length + 1);
                uint length = GetFinalPathNameByHandleW(file, name, name.Capacity, 0);
                uint attributes = BitConverter.ToUInt32(ReadInfo(file, 9, 8), 0); // FileAttributeTagInfo
                if (length != full.Length || !full.Equals(name.ToString(), StringComparison.OrdinalIgnoreCase) ||
                    (attributes & 0x410) != (directory ? 0x10u : 0u))
                    throw new IOException("Unsafe alias, redirect or wrong object type at " + path);
                lease.Id = Convert.ToHexString(ReadInfo(file, 18, 24)); // FileIdInfo
                if (!directory) {
                    if (BitConverter.ToUInt32(ReadInfo(file, 1, 24), 16) != 1) // FileStandardInfo
                        throw new IOException("Hard-linked file at " + path);
                    lease.reader = new FileStream(file, FileAccess.Read);
                    lease.Length = lease.reader.Length;
                    if (lease.Length > limit) throw new IOException("Composition byte budget exceeded at " + path);
                    lease.Stamp = lease.Id + ":" + Convert.ToHexString(SHA256.HashData(lease.reader));
                }
                return lease;
            } catch { lease.Dispose(); throw; }
        }
        public void Dispose() {
            if (reader != null) reader.Dispose();
            handle.Dispose();
        }
    }
}
'@
}

function Assert-CompositionOutputPath([string]$Path) {
    if ($Path.Length -gt 1024 -or $Path -cnotmatch '\A(?:Integration|\.governance/state/composition/(?:current|probes/[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}))/.+\z') {
        throw "Outside composition output roots: '$Path'."
    }
    foreach ($part in $Path.Split('/')) {
        if (!$part -or $part.Length -gt 255 -or $part -match '[\\:*?"<>|~\x00-\x1f]|[ .]\z|^\.git$|^(?:CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]) *(?:\.|$)') {
            throw "Unsafe composition path: '$Path'."
        }
    }
}

function Get-CompositionStamp([string]$Path) {
    $lease = [VoidAgent.CompositionLease]::Open($Path, $false, [long]::MaxValue)
    if (!$lease) { return 'absent' }
    try { return $lease.Stamp } finally { $lease.Dispose() }
}

function Assert-CompositionStamp([string]$Path, [string]$Expected) {
    if ((Get-CompositionStamp $Path) -cne $Expected) {
        throw "Composition file identity or content changed at '$Path'."
    }
}

function Get-CompositionDirectory($Session, [string]$Path, [switch]$Required) {
    if (!$Session.Pins.ContainsKey($Path)) {
        $pin = [VoidAgent.CompositionLease]::Open($Path, $true, 0)
        if (!$pin) {
            if ($Required) { throw "Missing composition directory '$Path'." }
            return 'absent'
        }
        $Session.Pins.Add($Path, $pin)
    }
    return $Session.Pins[$Path].Id
}

function Close-CompositionSession($Session) {
    foreach ($pin in $Session.Pins.Values) { $pin.Dispose() }
    if ($Session.Mutex) { $Session.Mutex.ReleaseMutex(); $Session.Mutex.Dispose() }
}

function Open-CompositionSession([string]$Root, [string]$OperationId) {
    if (!$IsWindows -or $Root -notmatch '^[A-Za-z]:[\\/].' -or $Root -match '[\x00-\x1f]|(?:^|[\\/])\.\.?(?:[\\/]|$)') {
        throw 'Composition transactions require a fully qualified local Windows workspace path.'
    }
    if ($OperationId -notmatch '\A[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}\z' -or [guid]$OperationId -eq [guid]::Empty) {
        throw 'Invalid composition operation ID.'
    }
    $Root = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $session = @{
        Root = $Root
        OperationId = $OperationId.ToLowerInvariant()
        Store = [IO.Path]::Combine($Root, '.governance\state\composition\transactions')
        Pins = @{}
        Mutex = $null
    }
    try {
        $ancestor = [IO.Path]::GetPathRoot($Root)
        foreach ($part in $Root.Substring($ancestor.Length).Split('\')) {
            $ancestor = [IO.Path]::Combine($ancestor, $part)
            $session.RootId = Get-CompositionDirectory $session $ancestor -Required
        }
        $created = $false
        $mutex = [Threading.Mutex]::new($true, "Global\VAW-Composition-$($session.RootId)", [ref]$created)
        if (!$created) { $mutex.Dispose(); throw 'Another composition transaction is active.' }
        $session.Mutex = $mutex
        if (Test-Path -LiteralPath "$Root\.governance\state\root-migration\pending.json" -ErrorAction Stop) {
            throw 'Resolve the pending workspace root migration before using composition operations.'
        }
        if (Test-Path -LiteralPath "$Root\.git" -ErrorAction Stop) {
            if (!(Get-Command Read-CompositionDefinition -CommandType Function -ErrorAction SilentlyContinue)) {
                . (Join-Path $PSScriptRoot 'Definition.ps1')
            }
            foreach ($part in $session.Pins.Keys) {
                if ($part -ine $Root -and (Test-Path -LiteralPath (Join-Path $part '.git'))) {
                    throw 'Workspace is inside another Git checkout.'
                }
            }
            $null = Get-CompositionDirectory $session "$Root\.git" -Required
            Assert-CompositionGitEnvironment
            $head = & git --no-optional-locks --no-lazy-fetch -C $Root rev-parse --verify HEAD
            if ($LASTEXITCODE -or (Read-CompositionDefinition $Root $head).Definition.schemaVersion -ne 2) {
                throw 'A Git checkout requires a verified workspace root definition.'
            }
        }
        $session.Journal = [IO.Path]::Combine($session.Store, $session.OperationId)
        $session.Staging = [IO.Path]::Combine($session.Store, "staging-$($session.OperationId)")
        return $session
    }
    catch { Close-CompositionSession $session; throw }
}

function Open-CompositionStore($Session, [switch]$Create) {
    $path = $Session.Root
    foreach ($part in '.governance', 'state', 'composition', 'transactions') {
        $path = [IO.Path]::Combine($path, $part)
        if ((Get-CompositionDirectory $Session $path) -eq 'absent') {
            if (!$Create) { return $false }
            [VoidAgent.CompositionLease]::CreateDirectory($path)
            $null = Get-CompositionDirectory $Session $path -Required
        }
        # A workspace may keep private Git history at .governance itself.
        if ($part -ne '.governance' -and (Test-Path -LiteralPath "$path\.git" -ErrorAction Stop)) {
            throw "Unexpected Git checkout within the composition store: '$path'."
        }
    }
    return $true
}

function Write-CompositionBytes([string]$Path, [byte[]]$Bytes) {
    $stream = [IO.File]::Open($Path, 'CreateNew', 'Write', 'None')
    try { $stream.Write($Bytes, 0, $Bytes.Length); $stream.Flush($true) }
    finally { $stream.Dispose() }
}

function Get-CompositionTransactionState([string]$Journal) {
    foreach ($name in 'rolled_back', 'reverting', 'committed') {
        $marker = [VoidAgent.CompositionLease]::Open("$Journal\$name", $false, 0)
        if ($marker) { $marker.Dispose(); return $name }
    }
    return 'prepared'
}

function Assert-CompositionStoreReady($Session) {
    if (!(Open-CompositionStore $Session)) { return }
    foreach ($entry in [IO.Directory]::EnumerateFileSystemEntries($Session.Store)) {
        $name = [IO.Path]::GetFileName($entry)
        if ($name -notmatch '\A(?:staging-)?[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}\z') {
            throw "Unknown entry in the composition journal store: '$name'."
        }
        if ($entry -eq $Session.Journal -or $entry -eq $Session.Staging) { throw "Composition operation ID already used: '$name'." }
        # A stage is never applied until the complete journal is visible.
        $null = Get-CompositionDirectory $Session $entry -Required
        if ($name.StartsWith('staging-')) { continue }
        if ((Get-CompositionTransactionState $entry) -notin 'committed', 'rolled_back') {
            throw "Unresolved composition transaction '$name'. Recover it before preparing again."
        }
    }
}

function Get-CompositionParents($Files) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $parents = [ordered]@{}
    foreach ($file in $Files) {
        if ($file.Path -isnot [string]) { throw 'Expected a string composition path.' }
        Assert-CompositionOutputPath $file.Path
        if (!$seen.Add($file.Path)) { throw "Duplicate composition path '$($file.Path)'." }
        $parts = $file.Path.Split('/')
        for ($i = 0; $i -lt $parts.Length - 1; $i++) {
            $path = $parts[0..$i] -join '/'
            # These ancestors belong to the journal store, never an output.
            if ($path -in '.governance', '.governance/state', '.governance/state/composition') { continue }
            if (!$parents.Contains($path)) { $parents.Add($path, $path) }
            elseif ($parents[$path] -cne $path) { throw "Ambiguous composition parent '$path'." }
        }
    }
    foreach ($parent in $parents.Keys) {
        if ($seen.Contains($parent)) { throw "Composition file is also a directory: '$parent'." }
        $parent
    }
}

function Get-CompositionParentId($Session, [string]$Relative) {
    $path = [IO.Path]::GetFullPath($Relative, $Session.Root)
    $id = Get-CompositionDirectory $Session $path
    if ($id -ne 'absent' -and (Test-Path -LiteralPath "$path\.git" -ErrorAction Stop)) {
        throw "Composition output is within a Git checkout: '$Relative'."
    }
    return $id
}

function New-CompositionWritePlan($Session, $Files, [long]$MaxBytes) {
    if ($MaxBytes -lt 0 -or $Files.Count -gt 4096) { throw 'Invalid composition byte budget or file count.' }
    $directories = @(foreach ($parent in Get-CompositionParents $Files) {
        $id = Get-CompositionParentId $Session $parent
        @{ Path = $parent; Before = $id; After = $id }
    })
    $used = 0L
    $items = @(foreach ($file in $Files) {
        if ($file.Bytes -isnot [byte[]] -or $file.Before -isnot [string] -or $file.Before -notmatch '\A(?:absent|[0-9a-f]{64})\z') {
            throw "Expected bytes and prior SHA256 or absent for '$($file.Path)'."
        }
        $path = [IO.Path]::GetFullPath($file.Path, $Session.Root)
        $lease = [VoidAgent.CompositionLease]::Open($path, $false, [long]::MaxValue)
        $stamp = 'absent'
        $length = 0L
        if ($lease) {
            try { $stamp = $lease.Stamp; $length = $lease.Length }
            finally { $lease.Dispose() }
        }
        if ($stamp.Split(':')[-1] -ne $file.Before) { throw "Composition preimage changed at '$path'." }
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($file.Bytes))
        $after = $stamp
        if ($hash -ne $file.Before) {
            $used += $length + $file.Bytes.LongLength
            if ($used -gt $MaxBytes) { throw "Composition byte budget exceeded at '$path'." }
            $after = $hash
        }
        @{ Path = $file.Path; Before = $stamp; After = $after }
    })
    # Reserve cluster rounding, the sealed manifest and space for recovery.
    $required = $used + 16MB + 16KB * ($items.Count + $directories.Count)
    if ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($Session.Root)).AvailableFreeSpace -lt $required) {
        throw "Insufficient disk space for composition and recovery ($required bytes required)."
    }
    return [ordered]@{
        Version = 1; OperationId = $Session.OperationId; RootId = $Session.RootId; Root = $Session.Root
        JournalId = $null; Directories = $directories; Files = $items
    }
}

function Publish-CompositionJournal($Session, $Plan, $Files) {
    $null = Open-CompositionStore $Session -Create
    $stage = $Session.Staging
    [VoidAgent.CompositionLease]::CreateDirectory($stage)
    $Plan.JournalId = Get-CompositionDirectory $Session $stage -Required
    for ($i = 0; $i -lt $Plan.Directories.Count; $i++) {
        $dir = $Plan.Directories[$i]
        if ($dir.Before -ne 'absent') { continue }
        $path = "$stage\dir-$i"
        [VoidAgent.CompositionLease]::CreateDirectory($path)
        $lease = [VoidAgent.CompositionLease]::Open($path, $true, 0)
        try { $dir.After = $lease.Id } finally { $lease.Dispose() }
    }
    for ($i = 0; $i -lt $Plan.Files.Count; $i++) {
        $file = $Plan.Files[$i]
        if ($file.Before -eq $file.After) { continue }
        $path = "$stage\new-$i"
        $payload = $Files[$i].Bytes
        if ($payload -isnot [byte[]] -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($payload)) -cne $file.After) {
            throw "Composition input changed for '$($file.Path)'."
        }
        Write-CompositionBytes $path $payload
        $stamp = Get-CompositionStamp $path
        if ($stamp.Split(':')[-1] -cne $file.After) { throw "Composition input changed for '$($file.Path)'." }
        $file.After = $stamp
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Plan -Depth 6 -Compress))
    if ($bytes.Length -gt 16MB) { throw 'Composition recovery manifest too large.' }
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    $Session.PlanDigest = $digest
    Write-CompositionBytes "$stage\$digest.json" $bytes
    $Session.Pins[$stage].Dispose()
    $Session.Pins.Remove($stage)
    # This single rename is the first point after which output writes are possible.
    [IO.Directory]::Move($stage, $Session.Journal)
    if ((Get-CompositionDirectory $Session $Session.Journal -Required) -cne $Plan.JournalId) {
        throw 'Composition journal identity changed.'
    }
}

function Read-CompositionJournal($Session) {
    if (!(Open-CompositionStore $Session)) { throw 'Missing composition journal store.' }
    $id = Get-CompositionDirectory $Session $Session.Journal -Required
    $paths = @([IO.Directory]::EnumerateFiles($Session.Journal, '*.json'))
    if ($paths.Count -ne 1 -or [IO.Path]::GetFileName($paths[0]) -cnotmatch '\A[A-F0-9]{64}\.json\z') {
        throw 'Missing or ambiguous composition recovery manifest.'
    }
    $lease = [VoidAgent.CompositionLease]::Open($paths[0], $false, 16MB)
    try {
        $digest = $lease.Stamp.Split(':')[-1]
        if ($digest -cne [IO.Path]::GetFileNameWithoutExtension($paths[0]) -or
            ($Session.ContainsKey('PlanDigest') -and $Session.PlanDigest -cne $digest)) {
            throw 'Composition recovery manifest digest mismatch.'
        }
        $json = [Text.UTF8Encoding]::new($false, $true).GetString($lease.ReadBytes())
        $plan = ConvertFrom-Json -InputObject $json -AsHashtable -Depth 6
    }
    finally { $lease.Dispose() }
    if ($plan.Version -ne 1 -or $plan.OperationId -cne $Session.OperationId -or $plan.JournalId -cne $id -or
        $plan.RootId -cne $Session.RootId -or $plan.Root -ne $Session.Root -or $plan.Files -isnot [array] -or
        $plan.Files.Count -lt 1 -or $plan.Files.Count -gt 4096 -or $plan.Directories -isnot [array]) {
        throw 'Composition journal does not match this workspace and operation.'
    }
    $parents = @(Get-CompositionParents $plan.Files)
    if ($parents.Count -ne $plan.Directories.Count) { throw 'Invalid composition parent count.' }
    for ($i = 0; $i -lt $parents.Count; $i++) {
        $dir = $plan.Directories[$i]
        if ($dir.Path -cne $parents[$i] -or $dir.After -cnotmatch '\A[A-F0-9]{48}\z' -or
            $dir.Before -cnotin 'absent', $dir.After) { throw 'Invalid composition parent record.' }
    }
    foreach ($file in $plan.Files) {
        $stamp = '\A[A-F0-9]{48}:[A-F0-9]{64}\z'
        if ($file.After -cnotmatch $stamp -or ($file.Before -cne 'absent' -and $file.Before -cnotmatch $stamp)) {
            throw 'Invalid composition preimage or output record.'
        }
    }
    return $plan
}

function Set-CompositionDirectory($Session, $Dir, [int]$Index) {
    $path = [IO.Path]::GetFullPath($Dir.Path, $Session.Root)
    if ($Dir.Before -eq 'absent') {
        $stage = "$($Session.Journal)\dir-$Index"
        $lease = [VoidAgent.CompositionLease]::Open($stage, $true, 0)
        try {
            if (!$lease -or $lease.Id -cne $Dir.After -or [IO.Directory]::GetFileSystemEntries($stage).Length) {
                throw "Changed staged directory for '$path'."
            }
        }
        finally { if ($lease) { $lease.Dispose() } }
        [IO.Directory]::Move($stage, $path)
    }
    if ((Get-CompositionParentId $Session $Dir.Path) -cne $Dir.After) {
        throw "Changed composition directory '$path'."
    }
}

function Set-CompositionFile($Session, $File, [int]$Index, [switch]$Revert) {
    $path = [IO.Path]::GetFullPath($File.Path, $Session.Root)
    $source = "$($Session.Journal)\new-$Index"
    $backup = "$($Session.Journal)\prior-$Index"
    $before = $File.Before
    $after = $File.After
    if ($Revert) {
        $source = $backup
        $backup = "$($Session.Journal)\withdrawn-$Index"
        $before, $after = $after, $before
    }
    # Preserve the actual prior file, including its ID, rather than recreating
    # it from text. A failed rename must never fall back to a copy or delete.
    $current = [VoidAgent.CompositionLease]::Open($path, $false, [long]::MaxValue)
    try {
        $actual = if ($current) { $current.Stamp } else { 'absent' }
        if ($Revert -and $actual -ceq $after) { return $false }
        # ReplaceFile can fail between its two renames. Recover the prior
        # object only with evidence of the unfinished replacement. A later
        # deletion of a published file has neither staging nor withdrawal.
        if ($Revert -and $actual -eq 'absent' -and $after -ne 'absent' -and
            ((Get-CompositionStamp "$($Session.Journal)\new-$Index") -ceq $before -or
             (Get-CompositionStamp $backup) -ceq $before)) {
            Assert-CompositionStamp $source $after
            [IO.File]::Move($source, $path)
            Assert-CompositionStamp $path $after
            return $true
        }
        if ($actual -cne $before) { throw "Composition file identity or content changed at '$path'." }
        Assert-CompositionStamp $backup 'absent'
        if ($after -ne 'absent') { Assert-CompositionStamp $source $after }
        if ($before -eq 'absent') { [IO.File]::Move($source, $path) }
        elseif ($after -eq 'absent') { [IO.File]::Move($path, $backup) }
        else { [IO.File]::Replace($source, $path, $backup) }
        Assert-CompositionStamp $path $after
        Assert-CompositionStamp $backup $before
        return $true
    }
    finally { if ($current) { $current.Dispose() } }
}

function Restore-CompositionJournal($Session) {
    if ((Open-CompositionStore $Session) -and (Get-CompositionDirectory $Session $Session.Journal) -eq 'absent' -and
        (Get-CompositionDirectory $Session $Session.Staging) -ne 'absent') {
        # The writer exited before the atomic journal publication. There are
        # no output writes to reverse, and no authority to sweep scratch data.
        return [pscustomobject]@{ OperationId = $Session.OperationId; Changed = @(); State = 'rolled_back'; Unpublished = $true }
    }
    $plan = Read-CompositionJournal $Session
    $state = Get-CompositionTransactionState $Session.Journal
    $changed = [Collections.Generic.List[string]]::new()
    if ($state -ne 'rolled_back') {
        if ($state -ne 'reverting') { Write-CompositionBytes "$($Session.Journal)\reverting" @() }
        foreach ($dir in $plan.Directories) {
            $actual = Get-CompositionParentId $Session $dir.Path
            if ($actual -cnotin $dir.Before, $dir.After) { throw "Changed composition directory '$($dir.Path)'." }
        }
        $issues = [Collections.Generic.List[string]]::new()
        for ($i = $plan.Files.Count - 1; $i -ge 0; $i--) {
            $file = $plan.Files[$i]
            if ($file.Before -eq $file.After) { continue }
            try {
                if (Set-CompositionFile $Session $file $i -Revert) { $changed.Add($file.Path) }
            }
            catch { $issues.Add("$($file.Path): $($_.Exception.Message)") }
        }
        if ($issues.Count) { throw ($issues -join ' | ') }
        foreach ($file in $plan.Files) {
            if ($file.Before -ne $file.After) {
                Assert-CompositionStamp ([IO.Path]::GetFullPath($file.Path, $Session.Root)) $file.Before
            }
        }
        for ($i = $plan.Directories.Count - 1; $i -ge 0; $i--) {
            $dir = $plan.Directories[$i]
            if ($dir.Before -ne 'absent' -or (Get-CompositionParentId $Session $dir.Path) -eq 'absent') { continue }
            $path = [IO.Path]::GetFullPath($dir.Path, $Session.Root)
            if ($Session.Pins[$path].Id -cne $dir.After) { throw "Changed composition directory '$path'." }
            $Session.Pins[$path].Dispose()
            $Session.Pins.Remove($path)
            # Never recurse. A new child belongs to someone else.
            [VoidAgent.CompositionLease]::DeleteEmptyDirectory($path, $dir.After)
        }
        Write-CompositionBytes "$($Session.Journal)\rolled_back" @()
    }
    [pscustomobject]@{ OperationId = $Session.OperationId; Changed = $changed.ToArray(); State = 'rolled_back' }
}

function Undo-CompositionWrite {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$OperationId
    )
    $ErrorActionPreference = 'Stop'
    $session = Open-CompositionSession $Root $OperationId
    try { Restore-CompositionJournal $session }
    catch { throw "Unresolved composition transaction '$OperationId': $($_.Exception.Message)" }
    finally { Close-CompositionSession $session }
}

function Invoke-CompositionWrite {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary[]]$Files,
        [Parameter(Mandatory)][long]$MaxBytes,
        [Parameter(Mandatory)][scriptblock]$Validate,
        [string]$OperationId = [guid]::NewGuid().ToString('D')
    )
    $ErrorActionPreference = 'Stop'
    $session = Open-CompositionSession $Root $OperationId
    try {
        Assert-CompositionStoreReady $session
        $plan = New-CompositionWritePlan $session $Files $MaxBytes
        $changed = [string[]]@(foreach ($item in $plan.Files) {
            if ($item.Before -ne $item.After) { $item.Path }
        })
        $null = & $Validate 'before'
        foreach ($dir in $plan.Directories) {
            if ((Get-CompositionParentId $session $dir.Path) -cne $dir.Before) {
                throw "Changed composition directory '$($dir.Path)'."
            }
        }
        foreach ($file in $plan.Files) {
            Assert-CompositionStamp ([IO.Path]::GetFullPath($file.Path, $session.Root)) $file.Before
        }
        if ($changed.Count -and !$PSCmdlet.ShouldProcess($session.Root, "Prepare composition $OperationId")) {
            return [pscustomobject]@{ OperationId = $null; Changed = $changed; State = 'planned' }
        }
        try {
            if ($changed.Count) {
                Publish-CompositionJournal $session $plan $Files
                for ($i = 0; $i -lt $plan.Directories.Count; $i++) {
                    Set-CompositionDirectory $session $plan.Directories[$i] $i
                }
                for ($i = 0; $i -lt $plan.Files.Count; $i++) {
                    $file = $plan.Files[$i]
                    if ($file.Before -ne $file.After) { $null = Set-CompositionFile $session $file $i }
                }
            }
            $null = & $Validate 'after'
            foreach ($dir in $plan.Directories) {
                if ((Get-CompositionParentId $session $dir.Path) -cne $dir.After) {
                    throw "Changed composition directory '$($dir.Path)'."
                }
            }
            foreach ($file in $plan.Files) {
                Assert-CompositionStamp ([IO.Path]::GetFullPath($file.Path, $session.Root)) $file.After
            }
            if (!$changed.Count) {
                return [pscustomobject]@{ OperationId = $null; Changed = $changed; State = 'unchanged' }
            }
            # No success marker unless the entire reversal is still possible.
            $null = Read-CompositionJournal $session
            for ($i = 0; $i -lt $plan.Files.Count; $i++) {
                $file = $plan.Files[$i]
                if ($file.Before -ne $file.After) {
                    Assert-CompositionStamp "$($session.Journal)\prior-$i" $file.Before
                }
            }
            Write-CompositionBytes "$($session.Journal)\committed" @()
            [pscustomobject]@{ OperationId = $session.OperationId; Changed = $changed; State = 'committed' }
        }
        catch {
            $failure = $_.Exception.Message
            if (!$session.Pins.ContainsKey($session.Journal)) { throw }
            try { $null = Restore-CompositionJournal $session }
            catch { throw "Unresolved composition transaction '$OperationId': $failure | $($_.Exception.Message)" }
            throw "Composition transaction '$OperationId' rolled back: $failure"
        }
    }
    finally { Close-CompositionSession $session }
}
