#Requires -Version 7.5
# Invoked by tools/Build.ps1 under the build lock, in a dedicated process.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BuildDirectory,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
    [string]$DotNetArchive
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tools = Join-Path $root 'tools'
$package = Join-Path $BuildDirectory 'package'
$deployment = Join-Path $BuildDirectory 'deployment'
$selector = Join-Path $root 'registry/deployment-host/current.json'
$backup = Join-Path $root 'recovery/tooling-update'
$legacyArchive = Join-Path $root 'recovery/tooling-legacy.zip'
$inventory = 'vaw/desktop-files.json'
$entries = @('Vaw.Setup.exe', 'Support', 'bridge', 'runtime')
. "$PSScriptRoot/Toolchain.ps1"
. "$root/operations/deployment-host.ps1"

function Get-DesktopFiles($Directory) {
    $files = @{}
    foreach ($entry in $entries) {
        $path = Join-Path $Directory $entry
        Assert-VawLocalPath $path
        if (!(Test-Path -LiteralPath $path)) { continue }
        if ([IO.File]::Exists($path) -ne ($entry -eq 'Vaw.Setup.exe')) { throw "Unexpected tool entry: $path" }
        foreach ($file in Get-VawToolFiles $path) {
            $files[[IO.Path]::GetRelativePath($Directory, $file)] = (Get-FileHash -LiteralPath $file).Hash
        }
    }
    $files
}

function Assert-DesktopIdle {
    $running = Get-Process -Name 'Vaw.Setup','Vaw.Bridge','Vaw.Deployment.Agent' -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith("$tools\", [StringComparison]::OrdinalIgnoreCase) }
    if ($running) { throw "Close the installed tools before updating: $($running.Path -join ', ')" }
}

function Assert-Inventory($Actual, $Expected) {
    if ($Actual.Count -ne $Expected.Count) { throw 'Desktop file inventory changed. Inspect the installed tools.' }
    foreach ($file in $Actual.Keys) {
        if ($Actual[$file] -cne $Expected[$file]) { throw "Inspect the extra or modified file before updating: $file" }
    }
}

function Move-ToolEntry($Source, $Destination) {
    if ([IO.Directory]::Exists($Source)) { [IO.Directory]::Move($Source, $Destination) }
    else { [IO.File]::Move($Source, $Destination) }
}

if ((Split-Path -Parent $BuildDirectory) -ine (Join-Path $root '.local') -or
    (Split-Path -Leaf $BuildDirectory) -cnotmatch '^build-[a-f0-9]{12}$') { throw 'Unexpected build location.' }
$manifest = Join-Path $tools $inventory
foreach ($path in $BuildDirectory,$selector,$backup,$manifest,$legacyArchive) { Assert-VawLocalPath $path }
if (Test-Path -LiteralPath $backup) { throw "Inspect the interrupted update in '$backup' before rebuilding." }
Assert-DesktopIdle
$existing = Get-DesktopFiles $tools
$legacy = $false
if (Test-Path -LiteralPath $manifest) {
    $recorded = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json -AsHashtable
    if ($recorded -isnot [Collections.IDictionary] -or !$recorded['Vaw.Setup.exe']) { throw 'Invalid desktop inventory.' }
    Assert-Inventory $existing $recorded
} elseif ($existing.Count) {
    # Preserve the entire first, untracked installation once. It may contain local edits.
    $legacy = $true
    if (Test-Path -LiteralPath $legacyArchive) { throw "Inspect the existing legacy archive: $legacyArchive" }
}
$install = @{ Revision = $Revision; Executable = Join-Path $deployment 'Vaw.Deployment.Agent.exe' }
if (Get-VawDeploymentHost -RuntimeRoot $root) {
    $install.PreviousSelectorSha256 = (Get-FileHash -LiteralPath $selector).Hash.ToLowerInvariant()
}
Set-Location -LiteralPath $BuildDirectory
Select-VawBuildSdk $root $BuildDirectory $DotNetArchive
$publish = @{
    OutputRoot = $package
    DeploymentOutput = $deployment
    ArtifactsPath = Join-Path $BuildDirectory 'artifacts'
    UseInstalledPowerShell = $true
}
& "$PSScriptRoot/Publish-VawSetup.ps1" @publish
foreach ($exe in "$package/Vaw.Setup.exe","$package/bridge/Vaw.Bridge.exe",$install.Executable) {
    if ([Diagnostics.FileVersionInfo]::GetVersionInfo($exe).ProductVersion -cnotlike "*+$Revision") {
        throw "Unexpected source revision for '$exe'."
    }
}
$install.Sha256 = (Get-FileHash -LiteralPath $install.Executable).Hash.ToLowerInvariant()
$probe = & $install.Executable --version
if ($LASTEXITCODE -or $probe -cne 'VAW deployment/1 GitHub CLI') { throw 'Deployment host probe failed.' }

# Refuse to discard private state or edits in a previously installed package.
$incoming = Get-DesktopFiles $package
if ($legacy) {
    foreach ($file in $existing.Keys) {
        if (!$incoming.ContainsKey($file)) { throw "Inspect the extra file before updating: $tools\$file" }
    }
}
[IO.Directory]::CreateDirectory("$package/vaw") | Out-Null
$incoming | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $package $inventory)
$changes = git -C $root status --porcelain
if ($LASTEXITCODE -or $changes -or (git -C $root rev-parse HEAD) -cne $Revision) {
    throw 'The VAW checkout changed during the build.'
}
Assert-DesktopIdle
$moves = [Collections.Generic.Stack[object]]::new()
[IO.Directory]::CreateDirectory("$backup/vaw") | Out-Null
try {
    foreach ($entry in $entries + $inventory) {
        $target = Join-Path $tools $entry
        $saved = Join-Path $backup $entry
        $next = Join-Path $package $entry
        if (Test-Path -LiteralPath $target) {
            Move-ToolEntry $target $saved
            $moves.Push(@($saved, $target))
        }
        Move-ToolEntry $next $target
        $moves.Push(@($target, $next))
    }
    Assert-Inventory (Get-DesktopFiles $backup) $existing
    $check = Start-Process -FilePath "$tools/Vaw.Setup.exe" -ArgumentList '--verify-package' -WindowStyle Hidden -Wait -PassThru
    if ($check.ExitCode) { throw "Installed Setup check failed ($($check.ExitCode))." }
    & "$root/operations/Install-DeploymentHost.ps1" @install
} catch {
    # A failure while finalizing host recovery can occur after the selector was committed.
    if ((Test-Path -LiteralPath $selector) -and
        (Get-FileHash -LiteralPath $selector).Hash -ine $install.PreviousSelectorSha256) {
        throw "Host selection changed. Inspect '$backup' and '$selector' before retrying. $_"
    }
    while ($moves.Count) {
        $move = $moves.Pop()
        Move-ToolEntry $move[0] $move[1]
    }
    [IO.Directory]::Delete("$backup/vaw")
    [IO.Directory]::Delete($backup)
    throw
}
Assert-VawLocalPath $backup
Assert-Inventory (Get-DesktopFiles $backup) $existing
if ($legacy) {
    [IO.Compression.ZipFile]::CreateFromDirectory($backup, $legacyArchive, [IO.Compression.CompressionLevel]::Fastest, $false)
    Write-Host "Saved the untracked desktop installation to $legacyArchive"
}
if ((Resolve-Path -LiteralPath $backup).ProviderPath -ieq $backup) {
    Remove-Item -LiteralPath $backup -Recurse -Force
}
Write-Host "Installed VAW $Revision. Open $tools\Vaw.Setup.exe"
