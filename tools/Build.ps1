#Requires -Version 5.1
# This entry point must also parse in stock Windows PowerShell.
[CmdletBinding()]
param([string]$PowerShellArchive, [string]$DotNetArchive)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. "$root/apps/Toolchain.ps1"
if ($env:OS -ne 'Windows_NT' -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'Use a 64-bit PowerShell session on Windows x64.'
}
if ($root -match '(^|[\\/])\.local([\\/]|$)') { throw 'Build from a permanent VAW checkout outside .local.' }
if (!(Test-Path -LiteralPath "$root/.git")) { throw 'Run this script from a Git clone of VAW.' }
$git = (Get-Command git.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$revision = & $git -C $root rev-parse --verify HEAD
if ($LASTEXITCODE -or $revision -cnotmatch '^[0-9a-f]{40}$') { throw 'Cannot identify the VAW commit.' }
$changes = & $git -C $root status --porcelain
if ($LASTEXITCODE -or $changes) { throw 'Build installed tools from a clean checkout. Check git status.' }

$shell = Join-Path $PSScriptRoot 'powershell'
$cache = Join-Path $PSScriptRoot 'vaw'
$lock = Join-Path $cache 'build.lock'
# Generated source paths are embedded in the binaries. A stable, exclusive
# directory keeps an identical rebuild from rotating the host recovery pair.
$work = Join-Path $root '.local/build-tools'
foreach ($path in $shell,$lock,$work) { Assert-VawLocalPath $path }
[IO.Directory]::CreateDirectory($cache) | Out-Null
if ($DotNetArchive) { $DotNetArchive = (Get-Item -LiteralPath $DotNetArchive).FullName }
$lease = [IO.FileStream]::new($lock, 'OpenOrCreate', 'ReadWrite', 'None', 4096, 'DeleteOnClose')
$created = $false
try {
    if (Test-Path -LiteralPath $work) { throw "Inspect the existing build directory before retrying: $work" }
    [IO.Directory]::CreateDirectory($work) | Out-Null
    $created = $true
    if (![IO.Directory]::Exists($shell)) {
        $archive = Get-VawVerifiedArchive $work $VawShellArchive $VawShellUrl $VawShellHash SHA256 $PowerShellArchive
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $unpacked = Join-Path $work 'shell'
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $unpacked)
        Assert-VawPortableShell $unpacked
        [IO.Directory]::Move($unpacked, $shell)
    } else { Assert-VawPortableShell $shell }

    # Use the verified shell in a child process. SDK selection and PATH changes end with it.
    $arguments = @('-NoProfile', '-NonInteractive', '-File', "$root/apps/Install-VawTools.ps1",
        '-BuildDirectory', $work, '-Revision', $revision)
    if ($DotNetArchive) { $arguments += @('-DotNetArchive', $DotNetArchive) }
    & (Join-Path $shell 'pwsh.exe') @arguments
    if ($LASTEXITCODE) { throw "VAW tooling build failed (exit $LASTEXITCODE). See the error above." }
} finally {
    try {
        Assert-VawLocalPath $work
        if ($created -and [IO.Directory]::Exists($work) -and (Resolve-Path -LiteralPath $work).ProviderPath -ieq $work) {
            Remove-Item -LiteralPath $work -Recurse -Force
        }
    } finally { $lease.Dispose() }
}
