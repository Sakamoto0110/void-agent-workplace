# Build a self-contained Windows package. This does not activate or deploy any workspace.
[CmdletBinding()]
param(
    [string]$OutputRoot,
    [string]$PowerShellArchive,
    [switch]$Zip
)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if (!$OutputRoot) {
    $OutputRoot = Join-Path $root ('.local/vaw-setup/windows-x64/' + [DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss'))
}
$output = [IO.Path]::GetFullPath($OutputRoot)
if (Test-Path -LiteralPath $output) { throw "The output already exists: '$output'." }
$archiveName = 'PowerShell-7.6.9-win-x64.zip'
$checksum = 'CE7484804C0F0AD4DDA10C958E71ACDAF7EEBFB22505C1B480F89E0E9F1DA94D'
if (!$PowerShellArchive) {
    $downloadRoot = Join-Path $root '.local/vaw-setup/downloads'
    [IO.Directory]::CreateDirectory($downloadRoot) | Out-Null
    $PowerShellArchive = Join-Path $downloadRoot $archiveName
    if (!(Test-Path -LiteralPath $PowerShellArchive -PathType Leaf)) {
        $download = Join-Path $downloadRoot ([Guid]::NewGuid().ToString('N') + '.tmp')
        try {
            $ProgressPreference = 'SilentlyContinue'
            Invoke-WebRequest "https://github.com/PowerShell/PowerShell/releases/download/v7.6.9/$archiveName" -OutFile $download
            if ((Get-FileHash -LiteralPath $download).Hash -ne $checksum) {
                throw 'The downloaded PowerShell archive differs from the published SHA-256.'
            }
            Move-Item -LiteralPath $download -Destination $PowerShellArchive
        } finally {
            if (Test-Path -LiteralPath $download) { Remove-Item -LiteralPath $download }
        }
    }
}
if ((Get-FileHash -LiteralPath $PowerShellArchive).Hash -ne $checksum) {
    throw "Portable PowerShell archive '$PowerShellArchive' differs from the published SHA-256."
}

& dotnet publish (Join-Path $PSScriptRoot 'Vaw.Setup/Vaw.Setup.csproj') -c Release -r win-x64 --self-contained -o $output
if ($LASTEXITCODE) { throw 'VAW Setup publish failed.' }
& dotnet publish (Join-Path $PSScriptRoot 'Vaw.Bridge/Vaw.Bridge.csproj') -c Release -r win-x64 --self-contained -o (Join-Path $output 'bridge')
if ($LASTEXITCODE) { throw 'VAW Bridge publish failed.' }
Expand-Archive -LiteralPath $PowerShellArchive -DestinationPath (Join-Path $output 'powershell')

$runtime = Join-Path $output 'runtime'
[IO.Directory]::CreateDirectory($runtime) | Out-Null
foreach ($name in 'src','adapters','capabilities','contracts','docs','examples','schemas','scripts','workplaces',
    'Activate.ps1','AGENTS.md','README.md','version.json','vaw.ps1') {
    $source = Join-Path $root $name
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $runtime -Recurse }
}
# The active runtime can contain private project profiles alongside the bundled templates.
$templates = [IO.Directory]::CreateDirectory((Join-Path $runtime 'profiles'))
foreach ($template in 'local-project','managed-project') {
    Copy-Item -LiteralPath (Join-Path $root "profiles/$template") -Destination $templates.FullName -Recurse
}
[IO.Directory]::CreateDirectory((Join-Path $runtime '.local/frozen-capabilities')) | Out-Null
$protections = [ordered]@{
    'worktree-closure' = 'Permanently retired worktree-closure/1. Preserve this protection.'
    'workspace-deployment' = 'Workspace deployment mutations require explicit owner release.'
}
foreach ($marker in $protections.Keys) {
    $activeMarker = Join-Path $root ".local/frozen-capabilities/$marker"
    $targetMarker = Join-Path $runtime ".local/frozen-capabilities/$marker"
    if (Test-Path -LiteralPath $activeMarker -PathType Leaf) { Copy-Item -LiteralPath $activeMarker -Destination $targetMarker }
    else { [IO.File]::WriteAllText($targetMarker, $protections[$marker]) }
}

Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Vaw.Setup/README.md') -Destination (Join-Path $output 'README.md')
$zipPath = $null
if ($Zip) {
    $zipPath = $output + '.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($output, $zipPath, [IO.Compression.CompressionLevel]::Fastest, $true)
}
[pscustomobject]@{ executable=(Join-Path $output 'Vaw.Setup.exe'); bundledPowerShell=$archiveName; archive=$zipPath } | ConvertTo-Json
