$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.Versioning\VoidAgent.Versioning.psm1') -Force

$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }

$versionPath = Join-Path $PSScriptRoot '..\version.json'
$version = Read-VoidAgentVersion -Path $versionPath
Assert-Equal 'void-agent-workplace' $version.productId 'Product ID mismatch.'
Assert-True ($version.version -cmatch '^[0-9]+(?:\.[0-9]+){3}$') 'Canonical VAW version must have four components.'
Assert-Equal '0.13.0' (Get-VoidAgentPublicVersion -Version '0.13.0.1') 'Public projection mismatch.'
Assert-Equal '2.0.0.0' (Get-VoidAgentNextVersion -Version '1.2.3.4' -Component major) 'Major increment mismatch.'
Assert-Equal '1.3.0.0' (Get-VoidAgentNextVersion -Version '1.2.3.4' -Component minor) 'Minor increment mismatch.'
Assert-Equal '1.2.4.0' (Get-VoidAgentNextVersion -Version '1.2.3.4' -Component patch) 'Patch increment mismatch.'
Assert-Equal '1.2.3.5' (Get-VoidAgentNextVersion -Version '1.2.3.4' -Component revision) 'Revision increment mismatch.'

$invalidRejected = $false
try { ConvertTo-VoidAgentVersionParts -Version '1.2.03.4' | Out-Null }
catch { $invalidRejected = $true }
Assert-True $invalidRejected 'Leading-zero version component must be rejected.'

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = Join-Path $tempRoot ('VoidAgentWorkplace-version-tests-' + [Guid]::NewGuid().ToString('N'))
$resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
if (-not $resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($resolvedTestRoot)).StartsWith('VoidAgentWorkplace-version-tests-', [StringComparison]::Ordinal)) {
    throw "Refusing to use unsafe test directory '$resolvedTestRoot'."
}
New-Item -ItemType Directory -Path $resolvedTestRoot | Out-Null

try {
    $copyPath = Join-Path $resolvedTestRoot 'version.json'
    $fixtureVersion = Get-Content -LiteralPath $versionPath -Raw | ConvertFrom-Json
    $fixtureVersion.version = '0.13.0.0'
    $fixtureVersion | ConvertTo-Json | Set-Content -LiteralPath $copyPath -Encoding utf8NoBOM
    $whatIf = Update-VoidAgentVersion `
        -Path $copyPath -Component revision -ExpectedVersion '0.13.0.0' -WhatIf
    Assert-Equal 'would_update' $whatIf.status 'WhatIf status mismatch.'
    Assert-Equal '0.13.0.0' (Read-VoidAgentVersion -Path $copyPath).version 'WhatIf changed the file.'

    $updated = Update-VoidAgentVersion `
        -Path $copyPath -Component revision -ExpectedVersion '0.13.0.0'
    Assert-Equal '0.13.0.1' $updated.version 'Revision update mismatch.'
    Assert-Equal '0.13.0' $updated.publicVersion 'Revision changed the public projection.'
    Assert-Equal '0.13.0.1' (Read-VoidAgentVersion -Path $copyPath).version 'Version file was not updated.'

    $staleRejected = $false
    try {
        Update-VoidAgentVersion `
            -Path $copyPath -Component patch -ExpectedVersion '0.13.0.0' | Out-Null
    }
    catch { $staleRejected = $true }
    Assert-True $staleRejected 'Stale expected version must fail closed.'

    $patchUpdate = Update-VoidAgentVersion `
        -Path $copyPath -Component patch -ExpectedVersion '0.13.0.1'
    Assert-Equal '0.13.1.0' $patchUpdate.version 'Patch update did not reset revision.'

    Write-Output "PASS: $script:assertions versioning assertions"
}
finally {
    if (Test-Path -LiteralPath $resolvedTestRoot -PathType Container) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
