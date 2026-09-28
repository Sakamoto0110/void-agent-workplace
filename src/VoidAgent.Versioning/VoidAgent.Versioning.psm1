Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
Import-Module $filesystemModule -Force

function Get-VoidAgentDefaultVersionPath {
    [CmdletBinding()]
    param()

    return [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\version.json'))
}

function Get-VoidAgentInstalledPackageRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $directory = [IO.DirectoryInfo](Split-Path -Parent ([IO.Path]::GetFullPath($Path)))
    while ($null -ne $directory) {
        if ((Test-Path -LiteralPath (Join-Path $directory.FullName 'void-package.json') -PathType Leaf) -or
            (Test-Path -LiteralPath (Join-Path $directory.FullName 'project-binding\runtime.json') -PathType Leaf)) {
            return $directory.FullName
        }
        $directory = $directory.Parent
    }
    return $null
}

function ConvertTo-VoidAgentVersionParts {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Version)

    $match = [regex]::Match(
        $Version,
        '^(?<major>0|[1-9][0-9]*)\.(?<minor>0|[1-9][0-9]*)\.(?<patch>0|[1-9][0-9]*)\.(?<revision>0|[1-9][0-9]*)$')
    if (-not $match.Success) {
        throw "Version '$Version' must use MAJOR.MINOR.PATCH.REVISION with four non-negative numeric components."
    }

    return [pscustomobject]@{
        Major = [long]$match.Groups['major'].Value
        Minor = [long]$match.Groups['minor'].Value
        Patch = [long]$match.Groups['patch'].Value
        Revision = [long]$match.Groups['revision'].Value
    }
}

function Get-VoidAgentPublicVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Version)

    $parts = ConvertTo-VoidAgentVersionParts -Version $Version
    return '{0}.{1}.{2}' -f $parts.Major, $parts.Minor, $parts.Patch
}

function Get-VoidAgentNextVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true)]
        [ValidateSet('major', 'minor', 'patch', 'revision')]
        [string]$Component
    )

    $parts = ConvertTo-VoidAgentVersionParts -Version $Version
    switch ($Component) {
        'major' { return '{0}.0.0.0' -f ($parts.Major + 1) }
        'minor' { return '{0}.{1}.0.0' -f $parts.Major, ($parts.Minor + 1) }
        'patch' { return '{0}.{1}.{2}.0' -f $parts.Major, $parts.Minor, ($parts.Patch + 1) }
        'revision' { return '{0}.{1}.{2}.{3}' -f $parts.Major, $parts.Minor, $parts.Patch, ($parts.Revision + 1) }
    }
}

function Read-VoidAgentVersion {
    [CmdletBinding()]
    param(
        [string]$Path = (Get-VoidAgentDefaultVersionPath),
        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\platform\version.schema.json')
    )

    $document = Read-VoidAgentJsonFile -Path $Path
    $testJson = Get-Command Test-Json -ErrorAction SilentlyContinue
    if ($null -eq $testJson -or -not $testJson.Parameters.ContainsKey('SchemaFile')) {
        throw 'Version schema validation requires PowerShell 7 with Test-Json -SchemaFile.'
    }
    if (-not ($document.Text | Test-Json -SchemaFile ([IO.Path]::GetFullPath($SchemaPath)) -ErrorAction Stop)) {
        throw "Version document '$($document.Path)' is invalid."
    }
    [void](ConvertTo-VoidAgentVersionParts -Version ([string]$document.Value.version))
    return $document.Value
}

function Update-VoidAgentVersion {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [ValidateSet('major', 'minor', 'patch', 'revision')]
        [string]$Component,
        [Parameter(Mandatory = $true)]
        [string]$ExpectedVersion
    )

    $resolvedPath = [IO.Path]::GetFullPath($Path)
    if (Get-VoidAgentInstalledPackageRoot -Path $resolvedPath) {
        throw "Cannot update a version inside an installed adapter package. Select the canonical product version file outside the package."
    }
    $current = Read-VoidAgentVersion -Path $resolvedPath
    if ([string]$current.version -cne $ExpectedVersion) {
        throw "Stale version update. Expected '$ExpectedVersion', actual '$($current.version)'."
    }
    $nextVersion = Get-VoidAgentNextVersion -Version ([string]$current.version) -Component $Component
    $next = [ordered]@{}
    if ($current.PSObject.Properties.Name -contains '$schema') {
        $next['$schema'] = [string]$current.'$schema'
    }
    $next.schemaVersion = 1
    $next.productId = [string]$current.productId
    $next.version = $nextVersion

    if ($PSCmdlet.ShouldProcess($resolvedPath, "Increment $Component version to '$nextVersion'")) {
        Write-VoidAgentJsonFile -Path $resolvedPath -Value ([pscustomobject]$next) | Out-Null
    }
    return [pscustomobject]@{
        status = if ($WhatIfPreference) { 'would_update' } else { 'updated' }
        path = $resolvedPath
        component = $Component
        previousVersion = [string]$current.version
        version = $nextVersion
        publicVersion = Get-VoidAgentPublicVersion -Version $nextVersion
    }
}

Export-ModuleMember -Function @(
    'ConvertTo-VoidAgentVersionParts',
    'Get-VoidAgentDefaultVersionPath',
    'Get-VoidAgentInstalledPackageRoot',
    'Get-VoidAgentNextVersion',
    'Get-VoidAgentPublicVersion',
    'Read-VoidAgentVersion',
    'Update-VoidAgentVersion'
)
