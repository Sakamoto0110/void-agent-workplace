$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force

$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('VoidAgentWorkplace-filesystem-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($tempRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Unsafe test directory '$testRoot'."
}
New-Item -ItemType Directory -Path $testRoot | Out-Null

try {
    $validPath = Join-Path $testRoot 'valid.json'
    $text = '{"value":"caf' + [char]0xE9 + '"}'
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    foreach ($withBom in @($false, $true)) {
        $contents = if ($withBom) { [byte[]](0xEF, 0xBB, 0xBF) + $bytes } else { $bytes }
        [IO.File]::WriteAllBytes($validPath, $contents)
        $document = Read-VoidAgentJsonFile -Path $validPath
        Assert-Equal ('caf' + [char]0xE9) $document.Value.value 'Valid UTF-8 content changed.'
        Assert-Equal $text $document.Text 'A leading UTF-8 BOM must not enter the JSON text.'
    }

    $invalidPath = Join-Path $testRoot 'invalid.json'
    $invalidBytes = [byte[]](0x7B, 0x22, 0x78, 0x22, 0x3A, 0x22, 0xFF, 0x22, 0x7D)
    foreach ($withBom in @($false, $true)) {
        $contents = if ($withBom) { [byte[]](0xEF, 0xBB, 0xBF) + $invalidBytes } else { $invalidBytes }
        [IO.File]::WriteAllBytes($invalidPath, $contents)
        $rejected = $false
        try { Read-VoidAgentJsonFile -Path $invalidPath | Out-Null }
        catch { $rejected = $_.Exception.Message -like '*not valid strict UTF-8 JSON*' }
        Assert-True $rejected "Malformed UTF-8 must be rejected (BOM=$withBom)."
    }

    [IO.File]::WriteAllBytes($invalidPath, ([byte[]](0xFF, 0xFE) + [Text.Encoding]::Unicode.GetBytes($text)))
    $utf16Rejected = $false
    try { Read-VoidAgentJsonFile -Path $invalidPath | Out-Null }
    catch { $utf16Rejected = $true }
    Assert-True $utf16Rejected 'UTF-16 must not be accepted as UTF-8.'

    $target = Join-Path $testRoot 'nested\record.json'
    Write-VoidAgentJsonFile -Path $target -Value @{ revision = 1 } | Out-Null
    Write-VoidAgentJsonFile -Path $target -Value @{ revision = 2 } | Out-Null
    Assert-Equal 2 (Read-VoidAgentJsonFile -Path $target).Value.revision 'Existing JSON was not replaced.'
    $hash = Get-VoidAgentFileHash -Path $target
    Write-VoidAgentJsonFile -Path $target -Value @{ revision = 3 } -WhatIf | Out-Null
    Assert-Equal $hash (Get-VoidAgentFileHash -Path $target) 'WhatIf changed existing JSON.'
    Assert-Equal 1 @(Get-ChildItem -LiteralPath (Split-Path -Parent $target) -File -Force).Count 'Successful replacement left temporary files.'

    Write-Output "PASS: $script:assertions filesystem assertions"
}
finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force
}
