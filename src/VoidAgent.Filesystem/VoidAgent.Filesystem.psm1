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
    # Retirement is permanent. The independent deployment hold survives a missing legacy folder.
    if ($Capability -in 'worktree-closure','workspace-deployment') { return $true }
    return (Test-Path -LiteralPath (Join-Path $root "policies/frozen-capabilities/$Capability")) -or
        (Test-Path -LiteralPath (Join-Path $root ".local/frozen-capabilities/$Capability"))
}

Export-ModuleMember -Function @(
    'Get-VoidAgentDataRoot',
    'Get-VoidAgentFileHash',
    'Read-VoidAgentJsonFile',
    'Resolve-VoidAgentContainedPath',
    'Test-VoidAgentCapabilityFreeze',
    'Test-VoidAgentRelativePath',
    'Write-VoidAgentJsonFile'
)
