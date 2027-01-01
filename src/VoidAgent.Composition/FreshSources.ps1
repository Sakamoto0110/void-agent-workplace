#Requires -Version 7.3

# Never run an installation, member script, recursive submodule operation or
# source update here. Existing repositories are observations, including dirt.
function Get-CompositionSourceCheckout {
    param([string]$Path, $Source)
    foreach ($file in $Path, (Join-Path $Path '.git'), (Join-Path $Path '.git/config')) {
        if ([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) {
            throw "Linked source or Git metadata for '$($Source.id)'."
        }
    }
    $top = & git --no-optional-locks -C $Path rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -or [IO.Path]::GetFullPath($top) -cne $Path) { throw 'The member is not its own Git checkout.' }
    $urls = @(& git --no-optional-locks -C $Path remote get-url --all origin 2>$null)
    if ($LASTEXITCODE -or $urls.Count -ne 1 -or
        ($urls[0] -creplace '\.git$','') -cne ($Source.repository -creplace '\.git$','')) {
        throw "Expected a single matching HTTPS origin for '$($Source.id)'."
    }
    $git = Get-CompositionGitState $Path
    [pscustomobject]@{
        Id=$Source.id; Root=$Path; Folder=$Source.folder; Remote=$Source.repository
        Commit=$git.Commit; Dirty=$git.Dirty
    }
}

function Measure-CompositionSourceStage {
    param([string]$Path, [long]$Limit)
    $bytes = 0L
    $stack = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $stack.Push([IO.DirectoryInfo]::new($Path))
    while ($stack.Count) {
        $directory = $stack.Pop()
        if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked acquisition directory.' }
        foreach ($item in $directory.EnumerateFileSystemInfos()) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked acquisition entry.' }
            if ($item -is [IO.DirectoryInfo]) { $stack.Push($item); continue }
            $bytes += $item.Length
            if ($bytes -gt $Limit) { throw 'Source acquisition exceeded its byte budget.' }
        }
    }
    $bytes
}

function Invoke-CompositionStageGit {
    param([string]$Stage, [string[]]$Arguments, [long]$Limit, [switch]$Network)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Get-Command git -CommandType Application | Select-Object -First 1).Source
    $start.WorkingDirectory = $Stage
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.Environment['GIT_TERMINAL_PROMPT'] = '0'
    $start.Environment['GCM_INTERACTIVE'] = 'never'
    $start.Environment['GIT_NO_LAZY_FETCH'] = '1'
    # Keep configured HTTPS credentials available for the fetch only. Never
    # apply user templates, hooks, smudge filters or newline conversions.
    if (!$Network) {
        $start.Environment['GIT_CONFIG_NOSYSTEM'] = '1'
        $start.Environment['GIT_CONFIG_GLOBAL'] = 'NUL'
        $null = $start.Environment.Remove('GIT_CONFIG_COUNT')
    }
    foreach ($arg in @('-c','core.hooksPath=NUL','-c','core.fsmonitor=false','-c','protocol.allow=never',
        '-c','protocol.https.allow=always','-c','http.followRedirects=false','-c','http.sslVerify=true',
        '-c','fetch.fsckObjects=true','-c','maintenance.auto=false') + $Arguments) {
        $start.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while (!$process.WaitForExit(250)) {
            if ($timer.Elapsed.TotalMinutes -gt 10) { throw 'Git acquisition timed out.' }
            $null = Measure-CompositionSourceStage $Stage $Limit
        }
        $null = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode) { throw "Git $($Arguments[0]) failed for the requested source." }
        $null = Measure-CompositionSourceStage $Stage $Limit
        $stdout.GetAwaiter().GetResult().TrimEnd()
    } finally {
        if (!$process.HasExited) { $process.Kill($true); $process.WaitForExit() }
        $process.Dispose()
    }
}

function New-CompositionSourceStage {
    param([string]$Stage, $Source, [long]$Limit)
    $null = Invoke-CompositionStageGit $Stage @('init','--quiet','--template=','--object-format=sha1') $Limit
    $null = Invoke-CompositionStageGit $Stage @('remote','add','origin',$Source.repository) $Limit
    $resolved = Invoke-CompositionStageGit $Stage @('remote','get-url','--all','origin') $Limit -Network
    if ($resolved -cne $Source.repository) { throw 'Git rewrote the requested origin.' }
    $null = Invoke-CompositionStageGit $Stage @('fetch','--quiet','--no-tags','--no-recurse-submodules',
        '--no-auto-maintenance','--depth=1','origin',$Source.commit) $Limit -Network
    $commit = Invoke-CompositionStageGit $Stage @('rev-parse','--verify',"$($Source.commit)^{commit}") $Limit
    if ($commit -cne $Source.commit) { throw 'The fetched object is not the requested commit.' }
    $bytes = Measure-CompositionSourceStage $Stage $Limit
    $entries = Invoke-CompositionStageGit $Stage @('ls-tree','-r','-l',$commit) $Limit
    foreach ($line in $entries -split '\r?\n') {
        if ($line -cnotmatch '^100(?:644|755) blob [a-f0-9]{40}\s+([0-9]+)\t') {
            throw 'Only regular files can be materialized. Review links and submodules separately.'
        }
        $bytes += [long]$Matches[1]
        if ($bytes -gt $Limit) { throw 'Source checkout would exceed its byte budget.' }
    }
    $null = Invoke-CompositionStageGit $Stage @('checkout','--quiet','--no-recurse-submodules','--detach',$commit) $Limit
    $check = Get-CompositionSourceCheckout $Stage $Source
    if ($check.Dirty -or $check.Commit -cne $commit) { throw 'The staged checkout differs from the requested source.' }
    Measure-CompositionSourceStage $Stage $Limit
}

function Get-CompositionSources {
    <#
    .SYNOPSIS
    Reads independent Git members from a reviewed definition without a local registration.
    .DESCRIPTION
    The workspace directory must already exist. Acquire explicitly permits a
    shallow HTTPS fetch of missing commits into new directories on Windows.
    Never overwrite, update or clean a checkout. A retry validates completed
    members, then stages missing members anew. RequireClean rejects dirty
    members before staging any missing source. Failed stages remain in .local
    for manual review. MaxBytes bounds new logical content including Git data.
    Download sampling is a stop condition, not an operating system disk quota.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][Collections.IDictionary]$Definition,
        [switch]$Acquire,
        [switch]$RequireClean,
        [string]$Revision,
        [switch]$ReportMissing,
        [long]$MaxBytes = 4GB
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if (!(Get-Command Get-CompositionGitState -CommandType Function -ErrorAction SilentlyContinue)) {
        . (Join-Path $PSScriptRoot 'Authority.ps1')
    }
    if ($ReportMissing -and $Acquire) { throw 'Inspection cannot acquire sources.' }
    if (![IO.Path]::IsPathFullyQualified($Root) -or $Root -match '^[\\/]{2}' -or $MaxBytes -lt 0) {
        throw 'Expected a local absolute workspace root and a nonnegative byte budget.'
    }
    foreach ($key in 'GIT_DIR','GIT_WORK_TREE','GIT_COMMON_DIR','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY',
        'GIT_ALTERNATE_OBJECT_DIRECTORIES','GIT_CONFIG_PARAMETERS','GIT_TEMPLATE_DIR') {
        if ([Environment]::GetEnvironmentVariable($key)) { throw "Conflicting Git context ($key)." }
    }
    $Root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
    $rootGit = Test-Path -LiteralPath (Join-Path $Root '.git')
    for ($part=$Root; $part; $part=[IO.Path]::GetDirectoryName($part)) {
        if (([IO.File]::GetAttributes($part) -band [IO.FileAttributes]::ReparsePoint) -or
            ($part -ine $Root -and (Test-Path -LiteralPath (Join-Path $part '.git')))) { throw 'Linked or Git-owned workspace root.' }
    }
    if ($rootGit) {
        if (!(Test-Path -LiteralPath (Join-Path $Root 'composition.json') -PathType Leaf)) {
            throw 'Linked or Git-owned workspace root.'
        }
        if (!$Revision) {
            if ($Acquire) { throw 'Acquisition requires the reviewed root revision.' }
            $Revision = (Get-CompositionGitState $Root).Commit
        }
        $approved = Read-CompositionDefinition $Root $Revision
        if ($approved.Definition.schemaVersion -ne 2 -or
            ($Definition.Contains('schemaVersion') -and
             (Get-CompositionObjectDigest $Definition) -cne (Get-CompositionObjectDigest $approved.Definition))) {
            throw 'Git-owned workspace root must match its reviewed composition.'
        }
        if ($Acquire -and !$Definition.Contains('schemaVersion')) { throw 'Acquisition needs the complete reviewed definition.' }
    } elseif ($Definition['schemaVersion'] -eq 2) {
        throw 'Missing workspace root Git metadata.'
    }
    $sources = @($Definition.sources)
    if (!$sources.Count -or $sources.Count -gt 256) { throw 'Invalid number of source definitions.' }
    $folders = @{}
    $ids = @{}
    $remotes = @{}
    foreach ($source in $sources) {
        if ($source.id -isnot [string] -or $source.folder -isnot [string] -or
            $source.repository -isnot [string] -or $source.commit -isnot [string] -or
            $source.id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]{0,119}\z' -or
            $source.folder -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]{0,119}(?<!\.)\z' -or
            $source.folder -in 'Integration','SDKs','Worktrees','Evidence','artifacts' -or
            ($rootGit -and $source.folder -in 'recipes','workplace.json','composition.json','README.md','Bootstrap.ps1','LICENSE') -or
            $source.folder -match '^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)' -or
            $source.repository -cnotmatch '\Ahttps://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?/[\w-]+/[A-Za-z0-9_][A-Za-z0-9_.-]*\.git\z' -or
            $source.commit -cnotmatch '\A[0-9a-f]{40}\z') {
            throw 'Invalid source identity, folder, credential-free HTTPS URL or commit pin.'
        }
        $folders.Add($source.folder,$source)
        $ids.Add($source.id,$true)
        $remotes.Add(($source.repository -creplace '\.git$',''),$true)
    }
    foreach ($entry in [IO.DirectoryInfo]::new($Root).EnumerateFileSystemInfos()) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked workspace entry.' }
        if ($entry.Name -eq '.governance') { continue }
        if ($folders.ContainsKey($entry.Name)) {
            if ($entry.Name -cne $folders[$entry.Name].folder -or $entry -isnot [IO.DirectoryInfo]) {
                throw 'Member path is occupied or differs in spelling.'
            }
        } elseif ($entry -is [IO.DirectoryInfo] -and (Test-Path -LiteralPath (Join-Path $entry.FullName '.git'))) {
            throw 'Unexpected Git member in workspace.'
        }
    }
    $existing = @{}
    $missing = @(foreach ($source in $sources) {
        $path = Join-Path $Root $source.folder
        if (![IO.Directory]::Exists($path)) { $source; continue }
        $checkout = Get-CompositionSourceCheckout $path $source
        if ($RequireClean -and $checkout.Dirty) { throw "A clean checkout is required for '$($source.id)'." }
        if ($Acquire -and $checkout.Commit -cne $source.commit) { throw "An existing commit differs for '$($source.id)'." }
        $existing[$source.id] = $checkout
    })
    if ($ReportMissing -or !$missing.Count) {
        foreach ($source in $sources) {
            if ($existing.ContainsKey($source.id)) { $existing[$source.id] }
            else {
                [pscustomobject]@{
                    Id=$source.id; Folder=$source.folder; Root=(Join-Path $Root $source.folder)
                    Remote=$source.repository; Commit=$null; Dirty=$false
                }
            }
        }
        return
    }
    if (!$Acquire) { throw "Missing source members: $($missing.id -join ', ')." }
    if (!$IsWindows) { throw 'Acquiring missing members requires Windows directory leases.' }
    if (!(Get-Command Open-CompositionSession -CommandType Function -ErrorAction SilentlyContinue)) {
        . (Join-Path $PSScriptRoot 'Transaction.ps1')
    }
    $session = Open-CompositionSession $Root ([guid]::NewGuid().ToString('D'))
    try {
        Assert-CompositionStoreReady $session
        $local = Join-Path $Root '.local'
        if ((Get-CompositionDirectory $session $local) -eq 'absent') {
            if ($MaxBytes -lt 1MB) { throw 'Insufficient source byte budget.' }
            [VoidAgent.CompositionLease]::CreateDirectory($local)
            $null = Get-CompositionDirectory $session $local -Required
        }
        foreach ($source in $missing) {
            $target = Join-Path $Root $source.folder
            $available = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Root)).AvailableFreeSpace
            $limit = [Math]::Min($MaxBytes, ($available - 64MB))
            if ($limit -lt 1MB) { throw 'Insufficient source budget or free space.' }
            if (Test-Path -LiteralPath $target) { throw 'An acquisition destination appeared.' }
            if ($rootGit) { Assert-CompositionSelection $Root $approved }
            $stage = Join-Path $local ('composition-source-' + [guid]::NewGuid().ToString('N'))
            [VoidAgent.CompositionLease]::CreateDirectory($stage)
            try {
                $lease = [VoidAgent.CompositionLease]::Open($stage,$true,0)
                if (!$lease) { throw 'Missing stage.' }
                try { $MaxBytes -= New-CompositionSourceStage $stage $source $limit }
                finally { $lease.Dispose() }
                if ($rootGit) { Assert-CompositionSelection $Root $approved }
                [IO.Directory]::Move($stage,$target)
            } catch { throw "Source acquisition stopped at '$stage'. $($_.Exception.Message)" }
        }
        $checked = @(Get-CompositionSources -Root $Root -Definition $Definition -RequireClean:$RequireClean -Revision $Revision)
        foreach ($item in $checked) {
            if ($item.Commit -cne $folders[$item.Folder].commit) { throw 'Source changed during acquisition.' }
        }
        $checked
    } finally { Close-CompositionSession $session }
}
