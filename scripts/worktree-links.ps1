[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('status','enable','sync','disable')][string]$Action,
    [string]$RepositoryPath = (Get-Location).ProviderPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$utf8 = [Text.UTF8Encoding]::new($false)

function Read-Git([string]$Directory, [string[]]$Arguments) {
    $output = & git --no-optional-locks -C $Directory @Arguments
    if ($LASTEXITCODE) { throw "Git $($Arguments[0]) failed in '$Directory'." }
    $output
}

function Assert-OrdinaryPath([string]$Path) {
    for ($cursor = $Path; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Refusing to traverse the link '$cursor'."
        }
    }
}

function Get-WorktreePaths([string]$Directory) {
    $inventory = (Read-Git $Directory @('worktree','list','--porcelain','-z')) -join "`n"
    if (!$inventory.EndsWith("`0`0")) { throw 'Git returned an incomplete worktree list.' }
    foreach ($record in $inventory.Split("`0`0", [StringSplitOptions]::RemoveEmptyEntries)) {
        $fields = $record.Split([char]0)
        if (!$fields[0].StartsWith('worktree ')) { throw 'Invalid worktree record.' }
        if ($fields -ccontains 'bare') { throw 'A primary working checkout is required.' }
        if ($fields -cmatch '^prunable( |$)') { continue }
        [IO.Path]::GetFullPath($fields[0].Substring(9))
    }
}

function Get-LinkPlan([string[]]$Paths, [string]$Root, [string]$Common) {
    $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.codex' }
    $codexRoot = [IO.Path]::GetFullPath((Join-Path $codexHome 'worktrees'))
    $claudeRoot = Join-Path $Root '.claude/worktrees'
    $layout = Join-Path $Root 'worktrees'
    foreach ($agent in 'codex','claude') { Assert-OrdinaryPath (Join-Path $layout $agent) }
    foreach ($target in $Paths) {
        if ($target.Equals($Root,$comparison)) { continue }
        $parent = [IO.Path]::GetDirectoryName($target)
        $grandparent = [IO.Path]::GetDirectoryName($parent)
        if ($parent.Equals((Join-Path $layout 'codex'),$comparison) -or $parent.Equals((Join-Path $layout 'claude'),$comparison)) {
            [pscustomobject]@{agent=[IO.Path]::GetFileName($parent); path=$target; target=$target; state='in_project'}
            continue
        } elseif ($grandparent -and $grandparent.Equals($codexRoot,$comparison)) {
            $agent = 'codex'
            $name = [IO.Path]::GetFileName($parent)
        } elseif ($parent.Equals($claudeRoot,$comparison)) {
            $agent = 'claude'
            $name = [IO.Path]::GetFileName($target)
        } else { continue }

        if (!(Test-Path -LiteralPath (Join-Path $target '.git') -PathType Leaf)) { continue }
        Assert-OrdinaryPath (Join-Path $target '.git')
        $observed = [IO.Path]::GetFullPath((Read-Git $target @('rev-parse','--path-format=absolute','--git-common-dir')))
        $top = [IO.Path]::GetFullPath((Read-Git $target @('rev-parse','--show-toplevel')))
        if (!$observed.Equals($Common,$comparison) -or !$top.Equals($target,$comparison)) {
            throw "The registered checkout at '$target' has changed."
        }
        $destination = Join-Path (Join-Path $layout $agent) $name
        $existing = Get-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue
        $state = 'missing'
        if ($existing) {
            $state = 'occupied'
            if ($existing.LinkType -in 'Junction','SymbolicLink') {
                $link = $existing.ResolveLinkTarget($false)
                if ($link -and $link.FullName.Equals($target,$comparison)) { $state = 'linked' }
            }
        }
        [pscustomobject]@{agent=$agent; path=$destination; target=$target; state=$state}
    }
}

function Protect-Layout([string]$Root, [string]$Common) {
    if (Read-Git $Root @('--literal-pathspecs','ls-files','--','worktrees')) { throw "The repository tracks files under 'worktrees/'." }
    $exclude = Join-Path $Common 'info/exclude'
    Assert-OrdinaryPath $exclude
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($exclude)) | Out-Null
    $stream = [IO.File]::Open($exclude,'OpenOrCreate','ReadWrite','Read')
    try {
        $reader = [IO.StreamReader]::new($stream,$utf8,$true,1024,$true)
        try { $rules = $reader.ReadToEnd() -split '\r?\n' } finally { $reader.Dispose() }
        if ('/worktrees/' -cnotin $rules) {
            $null = $stream.Seek(0,'End')
            $bytes = $utf8.GetBytes("`n/worktrees/`n")
            $stream.Write($bytes,0,$bytes.Length)
        }
    } finally { $stream.Dispose() }
    & git -C $Root check-ignore -q -- worktrees/
    if ($LASTEXITCODE) { throw "A higher priority Git rule exposes 'worktrees/' in this repository." }
}

function Get-HookText([string]$CommandPath) {
    # Quote the trusted installation path once as a POSIX shell word, including embedded apostrophes.
    $command = "'" + $CommandPath.Replace('\','/').Replace("'", "'\''") + "'"
    @(
        '#!/bin/sh'
        '# VAW worktree-links/1'
        'case "$1" in ""|*[!0]*) exit 0 ;; esac'
        'unset $(git rev-parse --local-env-vars)'
        ('if ! report=$(pwsh -NoProfile -NonInteractive -File ' + $command + ' -Action sync); then')
        '  printf "%s\n" "$report" >&2'
        'fi'
        'exit 0'
        ''
    ) -join "`n"
}

try {
    $runtime = Join-Path $PSScriptRoot 'runtime'
    $hookCommand = $PSCommandPath
    if (Test-Path -LiteralPath $runtime -PathType Container) {
        $manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../../void-package.json') -Raw | ConvertFrom-Json
        if (@($manifest.capabilities | Where-Object { $_.id -ceq 'worktree-links' -and $_.version -ceq '1' }).Count -ne 1) {
            throw 'This installed profile does not select worktree-links/1.'
        }
        $locator = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../runtime.json') -Raw | ConvertFrom-Json
        if (![IO.Path]::IsPathFullyQualified($locator.sourceRoot)) { throw 'The package must identify its absolute VAW installation root.' }
        $hookCommand = [IO.Path]::GetFullPath((Join-Path $locator.sourceRoot 'scripts/worktree-links.ps1'))
        if ($Action -eq 'enable' -and ![IO.File]::Exists($hookCommand)) { throw "Missing worktree links entry at '$hookCommand'." }
    } else { $runtime = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
    $paths = @(Get-WorktreePaths $RepositoryPath)
    $root = $paths[0]
    $common = [IO.Path]::GetFullPath((Read-Git $root @('rev-parse','--path-format=absolute','--git-common-dir')))
    Assert-OrdinaryPath $root
    Assert-OrdinaryPath $common
    $hook = [IO.Path]::GetFullPath((Read-Git $root @('rev-parse','--path-format=absolute','--git-path','hooks/post-checkout')))
    $localHook = Join-Path $common 'hooks/post-checkout'
    $expected = Get-HookText $hookCommand
    $lock = $null
    try {
        if ($Action -ne 'status') {
            Import-Module (Join-Path $runtime 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
            Assert-VoidAgentActivationAllowsWork -Path $root -RuntimeRoot $runtime
            $lockPath = Join-Path $common 'vaw-worktree-links.lock'
            Assert-OrdinaryPath $lockPath
            $timer = [Diagnostics.Stopwatch]::StartNew()
            while (!$lock) {
                try { $lock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None') }
                catch [IO.IOException] { if ($timer.Elapsed.TotalSeconds -ge 8) { throw }; Start-Sleep -Milliseconds 100 }
            }
            $paths = @(Get-WorktreePaths $root)
        }
        $hookState = 'custom'
        if ($hook.Equals($localHook,$comparison)) {
            Assert-OrdinaryPath $hook
            $hookState = if (![IO.File]::Exists($hook)) { 'absent' }
                elseif ([IO.File]::ReadAllText($hook) -ceq $expected) { 'enabled' } else { 'custom' }
        }
        if ($Action -in 'enable','disable' -and $hookState -eq 'custom') {
            throw "The repository uses a custom post-checkout hook. Keep it and add the documented sync command to its setup."
        }
        if ($Action -eq 'disable') {
            if ($hookState -eq 'enabled') { [IO.File]::Delete($hook) }
            @{status='disabled'; repository=$root} | ConvertTo-Json
            exit 0
        }
        $links = @(Get-LinkPlan $paths $root $common)
        if ($Action -ne 'status') {
            $destinations = [Collections.Generic.HashSet[string]]::new($(if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }))
            foreach ($entry in $links) {
                if (!$destinations.Add($entry.path) -or $entry.state -eq 'occupied') { throw "The worktree link destination is occupied: '$($entry.path)'." }
            }
            Protect-Layout $root $common
            foreach ($agent in 'codex','claude') { [IO.Directory]::CreateDirectory((Join-Path $root "worktrees/$agent")) | Out-Null }
            foreach ($entry in $links) {
                if ($entry.state -ne 'missing') { continue }
                if ($IsWindows) { New-Item -ItemType Junction -Path $entry.path -Target $entry.target -ErrorAction Stop | Out-Null }
                else { [IO.Directory]::CreateSymbolicLink($entry.path,$entry.target) | Out-Null }
                $entry.state = 'linked'
            }
            if ($Action -eq 'enable' -and $hookState -eq 'absent') {
                $folder = [IO.Path]::GetDirectoryName($hook)
                [IO.Directory]::CreateDirectory($folder) | Out-Null
                $temp = Join-Path $folder ("vaw-worktree-links-" + [guid]::NewGuid().ToString('N'))
                try {
                    [IO.File]::WriteAllText($temp,$expected,$utf8)
                    if (!$IsWindows) { [IO.File]::SetUnixFileMode($temp,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute,GroupRead,GroupExecute,OtherRead,OtherExecute') }
                    [IO.File]::Move($temp,$hook)
                } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
                $hookState = 'enabled'
            }
        }
        @{status='ok'; repository=$root; postCheckout=$hookState; worktrees=$links} | ConvertTo-Json -Depth 5
    } finally { if ($lock) { $lock.Dispose() } }
    exit 0
} catch {
    @{status='error'; message=$_.Exception.Message} | ConvertTo-Json
    exit 1
}
