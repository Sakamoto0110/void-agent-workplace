Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [IntPtr]::Size -ne 8) { throw 'The deployment laboratory requires x64 Windows.' }
if (!('Vaw.Lab.LabProcess' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'LabProcess.cs')
}

function Get-PlainLabPath([string]$Path) {
    if (![IO.Path]::IsPathFullyQualified($Path) -or $Path -notmatch '^[a-zA-Z]:[\\/]' -or
        $Path.Substring(2).Contains(':') -or $Path -match '[. ]([\\/]|$)') {
        throw "Expected an absolute local path. Received '$Path'."
    }
    $current = $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    while ($current) {
        if ([IO.File]::GetAttributes($current) -band [IO.FileAttributes]::ReparsePoint) {
            throw "Reparse point in '$Path'."
        }
        $current = [IO.Path]::GetDirectoryName($current)
    }
    return $full
}

function Get-LabRoot([string]$Path) {
    $root = Get-PlainLabPath $Path
    if ($root -ne [IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'), 'VAW-Deployment-Lab')) {
        throw 'Use the dedicated VAW deployment laboratory under the current user profile.'
    }
    return $root
}

function Get-LabChild([string]$Root, [string]$Path) {
    $target = Get-PlainLabPath $Path
    if (!$target.StartsWith($Root + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Destination is outside the laboratory.' }
    $relative = $target.Substring($Root.Length + 1)
    if ($relative -notmatch '^(Containment\\Child|VAW|PixieEngineWorkspace|PixieTemporary|StandaloneProject|GitRemotes|GitHubSimulator|PackageRegistry|Recovery|\.local|BuildInputs|Evidence\\inside)(\\|$)') {
        throw "Path is outside the authorized laboratory subtrees. Received '$relative'."
    }
    return $target
}

function Get-LabIdentity([string]$Root) {
    $name = [IO.File]::ReadAllText((Get-PlainLabPath "$Root\Containment\identity.txt"))
    if ($name -cnotmatch '^Vaw\.DeploymentLab\.[a-f0-9]{32}$') { throw 'Invalid laboratory profile.' }
    return $name
}
