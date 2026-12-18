# Build a self-contained Windows package. This does not activate or deploy any workspace.
[CmdletBinding()]
param(
    [string]$OutputRoot,
    [string]$PowerShellArchive,
    [switch]$Zip,
    [string]$ArtifactsPath,
    [switch]$UseInstalledPowerShell,
    [string]$DeploymentOutput
)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$version = (Get-Content -LiteralPath (Join-Path $root 'version.json') -Raw | ConvertFrom-Json).version
if ($version -isnot [string] -or $version -cnotmatch '^(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){3}$') {
    throw 'A four-component VAW product version is required.'
}
if (!$OutputRoot) {
    # Publishing stages a portable package. Installing it is a separate choice.
    $OutputRoot = Join-Path $PSScriptRoot ('Vaw.Setup/bin/publish/VAW-Setup-' + [DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss'))
}
$output = [IO.Path]::GetFullPath($OutputRoot)
if (Test-Path -LiteralPath $output) { throw "The output already exists: '$output'." }
. "$PSScriptRoot/Toolchain.ps1"
if ($UseInstalledPowerShell) {
    if ($PowerShellArchive) { throw 'Choose one source for PowerShell.' }
    $shell = Join-Path $root 'tools/powershell'
    Assert-VawPortableShell $shell
} else {
    $PowerShellArchive = Get-VawVerifiedArchive (Join-Path $root '.local/downloads/vaw') $VawShellArchive $VawShellUrl $VawShellHash SHA256 $PowerShellArchive
}
$bundle = @('-c','Release','-r','win-x64','--self-contained',"-p:Version=$version",
    '-p:PublishSingleFile=true','-p:IncludeNativeLibrariesForSelfExtract=true',
    '-p:EnableCompressionInSingleFile=true','-p:DebugType=embedded')
if ($ArtifactsPath) {
    $bundle += @('--artifacts-path', [IO.Path]::GetFullPath($ArtifactsPath), '--disable-build-servers', '-p:ContinuousIntegrationBuild=true')
}
& dotnet publish (Join-Path $PSScriptRoot 'Vaw.Setup/Vaw.Setup.csproj') @bundle -o $output
if ($LASTEXITCODE) { throw 'VAW Setup publish failed.' }
& dotnet publish (Join-Path $PSScriptRoot 'Vaw.Bridge/Vaw.Bridge.csproj') @bundle -o (Join-Path $output 'bridge')
if ($LASTEXITCODE) { throw 'VAW Bridge publish failed.' }
foreach ($folder in $output,(Join-Path $output 'bridge')) {
    if (Get-ChildItem -LiteralPath $folder -Filter '*.dll' -File) { throw "Loose DLL in $folder." }
}
if ($DeploymentOutput) {
    if (Test-Path -LiteralPath $DeploymentOutput) { throw 'Deployment output already exists.' }
    & dotnet publish (Join-Path $PSScriptRoot 'Vaw.Deployment.Agent/Vaw.Deployment.Agent.csproj') @bundle -o $DeploymentOutput
    if ($LASTEXITCODE) { throw 'VAW deployment host publish failed.' }
}
if ($UseInstalledPowerShell) {
    Copy-Item -LiteralPath $shell -Destination (Join-Path $output 'powershell') -Recurse -Force
} else {
    Expand-Archive -LiteralPath $PowerShellArchive -DestinationPath (Join-Path $output 'powershell')
}

$runtime = Join-Path $output 'runtime'
[IO.Directory]::CreateDirectory($runtime) | Out-Null
foreach ($name in 'src','adapters','capabilities','contracts','docs','examples','schemas','scripts','workplaces',
    'Activate.ps1','AGENTS.md','README.md','version.json','vaw.ps1') {
    $source = Join-Path $root $name
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $runtime -Recurse }
}
$operations = [IO.Directory]::CreateDirectory((Join-Path $runtime 'operations'))
# Ship only the readers. Maintenance records, bindings and packages are private.
foreach ($reader in 'installation.ps1','maintenance.ps1') {
    Copy-Item -LiteralPath (Join-Path $root "operations/$reader") -Destination $operations.FullName
}
# The active runtime can contain private project profiles alongside the bundled templates.
$templates = [IO.Directory]::CreateDirectory((Join-Path $runtime 'profiles'))
foreach ($template in 'local-project','managed-project') {
    $destination = $templates.CreateSubdirectory($template)
    foreach ($file in 'profile.json','composition.json','adapter-registry.json') {
        Copy-Item -LiteralPath (Join-Path $root "profiles/$template/$file") -Destination $destination.FullName
    }
}
[IO.Directory]::CreateDirectory((Join-Path $runtime 'policies/frozen-capabilities')) | Out-Null
$protections = [ordered]@{
    'worktree-closure' = 'Permanently retired worktree-closure/1. Preserve this protection.'
    'workspace-deployment' = 'Workspace deployment mutations require explicit owner release.'
}
foreach ($marker in $protections.Keys) {
    $activeMarker = Join-Path $root "policies/frozen-capabilities/$marker"
    $targetMarker = Join-Path $runtime "policies/frozen-capabilities/$marker"
    if (Test-Path -LiteralPath $activeMarker -PathType Leaf) { Copy-Item -LiteralPath $activeMarker -Destination $targetMarker }
    else { [IO.File]::WriteAllText($targetMarker, $protections[$marker]) }
}

$bundledVersion = (Get-Content -LiteralPath (Join-Path $runtime 'version.json') -Raw | ConvertFrom-Json).version
if ($bundledVersion -cne $version) { throw 'The runtime version changed during packaging.' }
if ($IsWindows) {
    foreach ($file in 'Vaw.Setup.exe','bridge/Vaw.Bridge.exe') {
        $info = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $output $file))
        if ($info.FileVersion -cne $version -or ($info.ProductVersion -split '[+]', 2)[0] -cne $version) {
            throw "The version of '$file' differs from the bundled VAW runtime."
        }
    }
    $check = Start-Process -FilePath (Join-Path $output 'Vaw.Setup.exe') -ArgumentList '--verify-package' -WindowStyle Hidden -Wait -PassThru
    if ($check.ExitCode -ne 0) { throw "Bundled Setup check failed ($($check.ExitCode))." }
    $null = & (Join-Path $output 'bridge/Vaw.Bridge.exe') --version
    if ($LASTEXITCODE) { throw 'Bundled Bridge check failed.' }
}

Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Vaw.Setup/README.md') -Destination (Join-Path $output 'README.md')
$zipPath = $null
if ($Zip) {
    $zipPath = $output + '.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($output, $zipPath, [IO.Compression.CompressionLevel]::Fastest, $true)
}
[pscustomobject]@{ version=$version; executable=(Join-Path $output 'Vaw.Setup.exe'); bundledPowerShell=$VawShellArchive; archive=$zipPath } | ConvertTo-Json
