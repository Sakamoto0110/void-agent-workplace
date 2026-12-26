Set-StrictMode -Version Latest

function Get-VoidAgentDataRoot {
    [CmdletBinding()]
    param()

    if ($env:LOCALAPPDATA) {
        return [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'VoidAgentWorkplace'))
    }
    if ($env:XDG_STATE_HOME) {
        return [IO.Path]::GetFullPath((Join-Path $env:XDG_STATE_HOME 'void-agent-workplace'))
    }

    $userProfile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    return [IO.Path]::GetFullPath((Join-Path $userProfile '.local/state/void-agent-workplace'))
}

function Test-VoidAgentRelativePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [switch]$AllowDot,

        [switch]$AllowWildcards
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path -eq '.') { return [bool]$AllowDot }
    if ([IO.Path]::IsPathRooted($Path) -or $Path -match '^[A-Za-z]:') { return $false }
    if ($Path.Contains('\') -or $Path.Contains("`r") -or
        $Path.Contains("`n") -or $Path.Contains([char]0)) { return $false }
    if (@($Path.Split('/')) -contains '..') { return $false }
    if (-not $AllowWildcards -and $Path.IndexOfAny([char[]]'*?[]') -ge 0) { return $false }
    return $true
}

function Resolve-VoidAgentContainedPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Root,

        [Parameter(Mandatory = $true)]
        [string]$RelativePath,

        [switch]$AllowDot
    )

    if (-not (Test-VoidAgentRelativePath -Path $RelativePath -AllowDot:$AllowDot)) {
        throw "Unsafe relative path '$RelativePath'."
    }

    $resolvedRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    $candidate = if ($RelativePath -eq '.') {
        $resolvedRoot
    }
    else {
        [IO.Path]::GetFullPath((Join-Path $resolvedRoot $RelativePath))
    }

    $comparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        [StringComparison]::OrdinalIgnoreCase
    }
    else {
        [StringComparison]::Ordinal
    }
    $prefix = $resolvedRoot + [IO.Path]::DirectorySeparatorChar
    if (-not $candidate.Equals($resolvedRoot, $comparison) -and
        -not $candidate.StartsWith($prefix, $comparison)) {
        throw "Relative path '$RelativePath' escapes '$resolvedRoot'."
    }

    return $candidate
}

function Read-VoidAgentJsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $resolvedPath = [IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        throw "JSON file does not exist: '$resolvedPath'."
    }

    try {
        $strictUtf8 = New-Object System.Text.UTF8Encoding -ArgumentList $false, $true
        $bytes = [IO.File]::ReadAllBytes($resolvedPath)
        $offset = 0
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and
            $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $offset = 3
        }
        $text = $strictUtf8.GetString($bytes, $offset, $bytes.Length - $offset)
        return [pscustomobject]@{
            Path = $resolvedPath
            Text = $text
            Value = $text | ConvertFrom-Json
        }
    }
    catch {
        throw "JSON file '$resolvedPath' is not valid strict UTF-8 JSON: $($_.Exception.Message)"
    }
}

function Write-VoidAgentJsonFile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        $Value,

        [int]$Depth = 30
    )

    $resolvedPath = [IO.Path]::GetFullPath($Path)
    if (-not $PSCmdlet.ShouldProcess($resolvedPath, 'Write atomic UTF-8 JSON')) {
        return $resolvedPath
    }

    $parent = Split-Path -Parent $resolvedPath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $temporaryPath = Join-Path $parent ('.' + [IO.Path]::GetFileName($resolvedPath) + '.' +
        [Guid]::NewGuid().ToString('N') + '.tmp')
    $backupPath = Join-Path $parent ('.' + [IO.Path]::GetFileName($resolvedPath) +
        '.' + [Guid]::NewGuid().ToString('N') + '.bak')
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $replacementCompleted = $false
    try {
        $json = $Value | ConvertTo-Json -Depth $Depth
        [IO.File]::WriteAllText($temporaryPath, $json + [Environment]::NewLine, $utf8NoBom)
        if (Test-Path -LiteralPath $resolvedPath -PathType Leaf) {
            [IO.File]::Replace($temporaryPath, $resolvedPath, $backupPath)
            $replacementCompleted = $true
        }
        else {
            [IO.File]::Move($temporaryPath, $resolvedPath)
        }
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath) {
            Remove-Item -LiteralPath $temporaryPath -Force
        }
        if ($replacementCompleted -and (Test-Path -LiteralPath $backupPath)) {
            Remove-Item -LiteralPath $backupPath -Force
        }
    }

    return $resolvedPath
}

function Get-VoidAgentFileHash {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}

# A release is private to one source runtime. Installed readers follow their
# runtime locator. A project, request, package or missing freeze cannot opt in.
function Test-DeploymentOwnerRelease([string]$Root) {
    try {
        if (![IO.Path]::IsPathFullyQualified($Root) -or $Root -match '^[\\/]{2}|\p{Cc}') { return $false }
        $root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
        if ($root -eq [IO.Path]::GetPathRoot($root) -or
            ($IsWindows -and [IO.DriveInfo]::new([IO.Path]::GetPathRoot($root)).DriveType -eq [IO.DriveType]::Network)) {
            return $false
        }
        $policies = [IO.Path]::Combine($root,'policies')
        $frozen = [IO.Path]::Combine($policies,'frozen-capabilities')
        $decisions = [IO.Path]::Combine($policies,'deployment')
        $directories = [Collections.Generic.Stack[string]]::new()
        for ($dir = [IO.DirectoryInfo]::new($root); $dir; $dir = $dir.Parent) {
            if ($dir.Name -ieq '.local') { return $false }
            $directories.Push($dir.FullName)
        }
        foreach ($path in (@($directories) + @($policies,$frozen,$decisions))) {
            $attr = [IO.File]::GetAttributes($path)
            if (!($attr -band [IO.FileAttributes]::Directory) -or
                ($attr -band [IO.FileAttributes]::ReparsePoint)) { return $false }
        }
        $file = [IO.Path]::Combine($decisions,'owner-release')
        $info = [IO.FileInfo]::new($file)
        if (!$info.Exists -or ($info.Attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Device)) -or
            $info.Length -gt 4096) { return $false }
        $header = "VAW deployment/1`nreleased`n54dd185229fc3960d0c48ff65e359c1e662421c5`n"
        $record = [Text.UTF8Encoding]::new($false,$true).GetString([IO.File]::ReadAllBytes($file))
        $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
        if (!$record.StartsWith($header,[StringComparison]::Ordinal) -or
            !$record.Substring($header.Length).Equals($root + "`n",$comparison)) { return $false }
        # A later hold wins. An inaccessible path is not evidence of absence.
        try {
            $null = [IO.File]::GetAttributes([IO.Path]::Combine($frozen,'deployment'))
            return $false
        } catch [IO.FileNotFoundException] { return $true }
    } catch { return $false }
}

function Test-VoidAgentCapabilityFreeze {
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-z0-9-]+$')][string]$Capability,
        [Parameter(Mandatory)][string]$RuntimeRoot
    )
    $root = [IO.Path]::GetFullPath($RuntimeRoot)
    if ((Split-Path -Leaf $root) -ceq 'runtime' -and
        (Split-Path -Leaf (Split-Path -Parent $root)) -ceq 'scripts') {
        $locator = Join-Path $root '../../runtime.json'
        $source = (Read-VoidAgentJsonFile -Path $locator).Value.sourceRoot
        if (![IO.Path]::IsPathFullyQualified([string]$source)) {
            throw 'The installed runtime is missing its absolute source root.'
        }
        $root = [IO.Path]::GetFullPath($source)
    }
    # The retired capability and the legacy deploy route never follow deployment/1.
    if ($Capability -in 'worktree-closure','workspace-deployment','workspace-cleanup') { return $true }
    if ($Capability -eq 'deployment') { return !(Test-DeploymentOwnerRelease $root) }
    return (Test-Path -LiteralPath (Join-Path $root "policies/frozen-capabilities/$Capability") -ErrorAction Stop)
}

# Historical compositions are pinned inputs. Translate only known retired
# versions in the effective selection, without changing the pinned bytes.
function Get-VoidAgentEffectiveCapabilities($Capabilities) {
    $legacy = @($Capabilities | Where-Object { $_.id -ceq 'workspace-deployment' })
    if ($legacy.Count -gt 1) { throw "Duplicate capability 'workspace-deployment'." }
    if (@($Capabilities | Where-Object id -In 'workspace-cleanup','build-artifacts').Count -gt 1) {
        throw 'A profile cannot select multiple artifact policies.'
    }
    foreach ($entry in $Capabilities) {
        if ($entry.id -ceq 'workspace-deployment' -and $entry.version -ceq '1') { continue }
        if ($entry.id -ceq 'workspace-cleanup' -and $entry.version -ceq '2') {
            [pscustomobject][ordered]@{id='build-artifacts';version='1'}
            continue
        }
        $entry
    }
}

Export-ModuleMember -Function @(
    'Get-VoidAgentEffectiveCapabilities',
    'Get-VoidAgentDataRoot',
    'Get-VoidAgentFileHash',
    'Read-VoidAgentJsonFile',
    'Resolve-VoidAgentContainedPath',
    'Test-VoidAgentCapabilityFreeze',
    'Test-VoidAgentRelativePath',
    'Write-VoidAgentJsonFile'
)
