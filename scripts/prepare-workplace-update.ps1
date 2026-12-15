[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DestinationRoot,
    [string]$ActivationPath,
    [string]$BindingsPath,
    [string]$ProfilesPath,
    [string]$WorkplacesPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    . (Join-Path $root 'src/VoidAgent.Filesystem/Storage.ps1')

try {
    Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
    Import-Module (Join-Path $root 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force
    Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1')
    Import-Module (Join-Path $root 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -Force
    if (-not $ActivationPath) {
        $selection = (Read-VoidAgentJsonFile -Path (Join-Path (Get-VawStateDirectory $root Selection) 'installation.json')).Value
        if ($selection.schemaVersion -ne 1) { throw 'Unsupported installation context.' }
        $ActivationPath = [IO.Path]::GetFullPath([string]$selection.activationPath, $root)
    }
    $ActivationPath = [IO.Path]::GetFullPath($ActivationPath)
    $selectionHash = Get-VoidAgentFileHash -Path $ActivationPath
    $record = Read-VoidAgentJsonFile -Path $ActivationPath
    $active = $record.Value
    Import-Module (Join-Path $root 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    if ($active.PSObject.Properties['workplacePath'] -and $active.workplacePath) {
        Assert-VoidAgentActivationAllowsWork -Path $active.workplacePath -RuntimeRoot $root
    }
    $activeRegistry = [string]$active.bindingsPath
    if (-not [IO.Path]::IsPathFullyQualified($activeRegistry) -or -not (Test-Path -LiteralPath $activeRegistry -PathType Leaf)) {
        throw 'The current activation must name an existing absolute binding registry.'
    }
    if (-not $BindingsPath) { $BindingsPath = $activeRegistry }
    $qualificationRegistry = [IO.Path]::GetFullPath($BindingsPath)
    $inputHashes = [ordered]@{}
    $inputHashes[$record.Path] = $selectionHash
    foreach ($registry in (@($activeRegistry, $qualificationRegistry) | Select-Object -Unique)) {
        foreach ($path in @($registry, (Get-VoidAgentWorkplaceBindingsPath -BindingsPath $registry))) {
            $inputHashes[$path] = Get-VoidAgentFileHash -Path $path
        }
    }

    $destination = [IO.Path]::GetFullPath($DestinationRoot)
    if (Test-Path -LiteralPath $destination -PathType Leaf) { throw "The generation destination '$destination' must be a directory." }
    foreach ($name in @('packages', 'package-inventory.json', 'prepared-update.json')) {
        $output = Join-Path $destination $name
        if (Test-Path -LiteralPath $output) { throw "Candidate output '$output' already exists. Use a new generation directory." }
    }
    for ($cursor = $destination; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "The update destination crosses a reparse point at '$cursor'."
        }
    }

    $previousPackages = @($active.packages)
    if ($previousPackages.Count -eq 0) { throw 'The current activation has no packages to update.' }
    $packagedDefinitions = Join-Path $previousPackages[0] 'project-binding/scripts/runtime'
    if (-not $ProfilesPath) { $ProfilesPath = Join-Path $packagedDefinitions 'profiles' }
    if (-not $WorkplacesPath) { $WorkplacesPath = Join-Path $packagedDefinitions 'workplaces' }

    $workplace = @{
        WorkplacePath = [string]$active.workplacePath
        BindingsPath = $qualificationRegistry
        ProfilesPath = [IO.Path]::GetFullPath($ProfilesPath)
        WorkplacesPath = [IO.Path]::GetFullPath($WorkplacesPath)
    }
    $resolved = Resolve-VoidAgentWorkplaceBinding @workplace
    if ($resolved.status -cne 'workplace_bound') { throw ($resolved | ConvertTo-Json -Depth 12 -Compress) }

    $packages = @{}
    $members = @{}
    foreach ($member in $resolved.members) { $members[$member.profileId] = $member }
    foreach ($packagePath in $previousPackages) {
        $previousRoot = [IO.Path]::GetFullPath([string]$packagePath)
        if ($destination.StartsWith($previousRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'The update destination cannot be inside a selected package.'
        }
        $manifest = (Read-VoidAgentJsonFile -Path (Join-Path $previousRoot 'void-package.json')).Value
        $profileId = [string]$manifest.profileId
        $agent = [string]$manifest.agentId
        if ($agent -cnotin @('codex', 'claude') -or -not $members.ContainsKey($profileId) -or
            $manifest.workplace.id -cne $resolved.workplaceId) {
            throw "The new workplace cannot update selected package '$previousRoot'."
        }
        $relativePath = "packages/$profileId/$agent"
        if ($packages.ContainsKey($relativePath)) { throw "Duplicate selected package for '$profileId/$agent'." }
        $packages[$relativePath] = @{
            ProfilePath = [string]$members[$profileId].profilePath
            Adapter = $agent
            DestinationRoot = Resolve-VoidAgentContainedPath -Root $destination -RelativePath $relativePath
            BindingsPath = $activeRegistry
            WorkplaceId = [string]$resolved.workplaceId
            WorkplacesPath = $workplace.WorkplacesPath
        }
    }
    foreach ($agent in @($packages.Values | ForEach-Object Adapter | Sort-Object -Unique)) {
        foreach ($profileId in $members.Keys) {
            if (-not $packages.ContainsKey("packages/$profileId/$agent")) { throw "Missing selected package for '$profileId/$agent'." }
        }
    }

    New-Item -ItemType Directory -Path (Join-Path $destination 'packages') | Out-Null
    $installed = @(foreach ($relativePath in ($packages.Keys | Sort-Object)) {
        $install = $packages[$relativePath]
        Install-VoidAgentProfileAdapter @install
    })
    $packageRoots = @($installed.destinationRoot)
    $candidate = Resolve-VoidAgentWorkplaceBinding @workplace -PackageRoot $packageRoots
    if ($candidate.status -cne 'workplace_bound' -or -not $candidate.packages.checked) {
        throw ($candidate | ConvertTo-Json -Depth 12 -Compress)
    }

    $inventory = [ordered]@{ roots = $packageRoots; files = [ordered]@{} }
    foreach ($packagePath in $packageRoots) {
        foreach ($item in (Get-ChildItem -LiteralPath $packagePath -Recurse -Force | Sort-Object FullName)) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked package input '$($item.FullName)'." }
            if (-not $item.PSIsContainer) { $inventory.files[$item.FullName] = Get-VoidAgentFileHash -Path $item.FullName }
        }
    }
    foreach ($path in $inputHashes.Keys) {
        if ((Get-VoidAgentFileHash -Path $path) -cne $inputHashes[$path]) {
            throw "Update input '$path' changed during preparation. Prepare a new generation against the current selection."
        }
    }

    $inventoryPath = Write-VoidAgentJsonFile -Path (Join-Path $destination 'package-inventory.json') -Value $inventory
    $report = [ordered]@{
        status = 'prepared'
        activationPath = $record.Path
        activationSha256 = $selectionHash
        qualificationBindingsPath = $qualificationRegistry
        inputHashes = $inputHashes
        packages = $installed
        selection = [ordered]@{
            platformVersion = $candidate.platformVersion
            profileRevision = $candidate.profileRevision
            workplaceRevision = $candidate.workplaceRevision
            workplacePath = $candidate.workplacePath
            bindingsPath = $activeRegistry
            packages = $packageRoots
            packageInventoryPath = $inventoryPath
            packageInventorySha256 = Get-VoidAgentFileHash -Path $inventoryPath
        }
    }
    $report['receiptPath'] = Join-Path $destination 'prepared-update.json'
    Write-VoidAgentJsonFile -Path $report.receiptPath -Value $report | Out-Null
    $report | ConvertTo-Json -Depth 12
    exit 0
}
catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
}
