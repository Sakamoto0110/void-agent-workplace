# Local installation entrypoint. Native package commands remain the implementation.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('resolve','list','show','check-docs')][string]$Action,
    [ValidateSet('codex','claude')][string]$Agent = 'codex',
    [string]$Name,
    [string]$SelectionPath
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
try {
    $root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')).TrimEnd('/','\')
    . (Join-Path $root 'src/VoidAgent.Filesystem/Storage.ps1')
    $prefix = $root + [IO.Path]::DirectorySeparatorChar
    # A local context identifies one active installation; retained copies stay inspectable.
    if (Test-Path -LiteralPath (Join-Path (Get-VawStateDirectory $root Selection) 'installation.json') -PathType Leaf) {
        $contextOutput = & (Join-Path $PSScriptRoot 'installation.ps1')
        $contextExit = $LASTEXITCODE
        if ($contextExit -ne 0) { $contextOutput | Write-Output; exit $contextExit }
    }

    function LocalPath([string]$value) {
        $path = [IO.Path]::GetFullPath($value)
        if (-not $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Maintenance paths must remain inside this installation.' }
        $cursor = $path
        while ($cursor) {
            $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
            if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Maintenance paths cannot traverse a reparse point.' }
            $cursor = [IO.Path]::GetDirectoryName($cursor)
        }
        return $path
    }
    function CheckHash([string]$path, [string]$expected) {
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected) { throw "Maintenance input changed: $path" }
    }
    function InvokeNative([string]$file, [hashtable]$parameters) {
        $request = @{ file = $file; parameters = $parameters } | ConvertTo-Json -Depth 20 -Compress
        $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($request))
        $command = '$ErrorActionPreference="Stop"; $global:LASTEXITCODE=0; $r=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("' + $payload + '")) | ConvertFrom-Json -AsHashtable; $p=$r.parameters; & $r.file @p; exit $LASTEXITCODE'
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $executable = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        $output = @(& $executable -NoProfile -NonInteractive -EncodedCommand $encoded)
        $code = $LASTEXITCODE
        if ($code -ne 0) { $output | Write-Output; exit $code }
        return ($output -join [Environment]::NewLine)
    }
    if (($Action -eq 'show' -and -not $Name) -or ($Action -ne 'show' -and $Name)) { throw 'Name is required only for show.' }
    $legacy = Join-Path $root '.local/maintenance/active.json'
    $current = Join-Path $root 'installations/maintenance/active.json'
    $hasLegacy = Test-Path -LiteralPath $legacy -ErrorAction Stop
    $hasCurrent = Test-Path -LiteralPath $current -ErrorAction Stop
    $state = Get-VawStateDirectory $root Selection
    $legacyState = $state -eq (Join-Path $root '.local')
    $configured = (Test-Path -LiteralPath "$state/installation.json") -or (Test-Path -LiteralPath "$state/maintenance-window.json")
    if (($hasCurrent -and $hasLegacy) -or ($configured -and (($legacyState -and $hasCurrent) -or (!$legacyState -and $hasLegacy)))) {
        throw 'Conflicting installation and maintenance selectors.'
    }
    if (!$SelectionPath) { $SelectionPath = if ($hasLegacy) { $legacy } else { $current } }
    $selected = LocalPath $SelectionPath
    $selection = Get-Content -LiteralPath $selected -Raw | ConvertFrom-Json -AsHashtable
    if ($selection.profileId -cne 'vaw-maintenance' -or
        ![IO.Path]::IsPathFullyQualified($selection.repositoryRoot) -or
        ![IO.Path]::GetFullPath($selection.repositoryRoot).TrimEnd('/','\').Equals($root, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Maintenance selection belongs to another repository or profile.'
    }
    $portable = $selection.schemaVersion -eq 2
    if ($portable) {
        # The original selector and inventory are immutable evidence. Treat their absolute paths as labels only.
        $edition = $selection.edition
        if ($legacyState -or $hasLegacy -or $edition -cnotmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*[a-zA-Z0-9]$') {
            throw 'Invalid maintenance generation.'
        }
        $generation = LocalPath (Join-Path $root "installations/maintenance/$edition")
        $source = LocalPath (Join-Path $generation 'source-selection.json')
        CheckHash $source $selection.sourceSelectionSha256
        $prior = Get-Content -LiteralPath $source -Raw | ConvertFrom-Json -AsHashtable
        if ($prior.schemaVersion -ne 1 -or $prior.profileId -cne $selection.profileId -or
            $prior.profileRevision -cne $selection.profileRevision -or $prior.packages.Count -ne 2 -or
            ![IO.Path]::IsPathFullyQualified($prior.repositoryRoot)) { throw 'Invalid original maintenance identity.' }
        $origin = [IO.Path]::Combine($prior.repositoryRoot,'.local','deployments',$edition)
        $config = 'operations/tracking/installation-maintenance/checkdocs.json'
        if ($prior.inventoryPath -cne [IO.Path]::Combine($origin,'maintenance-package-inventory.json') -or
            $prior.bindingsPath -cne [IO.Path]::Combine($origin,'registry','maintenance','bindings.json') -or
            $prior.configuration -cne [IO.Path]::Combine($prior.repositoryRoot,$config.Replace('/',[IO.Path]::DirectorySeparatorChar))) {
            throw 'Unexpected original maintenance paths.'
        }
        $bindings = LocalPath (Join-Path $generation 'registry/maintenance/bindings.json')
        $inventoryPath = LocalPath (Join-Path $generation 'maintenance-package-inventory.json')
        $configuration = LocalPath (Join-Path $root $config)
        CheckHash $configuration $prior.configurationSha256
        CheckHash $bindings $prior.bindingsSha256
        CheckHash $inventoryPath $prior.inventorySha256
        $inventory = Get-Content -LiteralPath $inventoryPath -Raw | ConvertFrom-Json -AsHashtable
        if ($inventory.roots.Count -ne 2) { throw 'Unexpected maintenance root count.' }
        $packages = @{}
        foreach ($role in 'codex','claude') {
            $original = [IO.Path]::Combine($origin,'packages','vaw-maintenance',$role)
            if ($prior.packages[$role] -cne $original -or $original -cnotin $inventory.roots) { throw 'Unexpected maintenance package root.' }
            $packages[$role] = LocalPath (Join-Path $generation "packages/vaw-maintenance/$role")
        }
        $originalRoots = $prior.packages
    } elseif ($selection.schemaVersion -eq 1 -and !$hasCurrent -and $selected -ne $current -and !($configured -and !$legacyState)) {
        $bindings = LocalPath $selection.bindingsPath
        $inventoryPath = LocalPath $selection.inventoryPath
        $configuration = LocalPath $selection.configuration
        CheckHash $bindings $selection.bindingsSha256
        CheckHash $inventoryPath $selection.inventorySha256
        CheckHash $configuration $selection.configurationSha256
        $inventory = Get-Content -LiteralPath $inventoryPath -Raw | ConvertFrom-Json -AsHashtable
        $packages = $originalRoots = $selection.packages
        if ($packages[$Agent] -cnotin $inventory.roots) { throw 'Selected maintenance package is not qualified.' }
    } else { throw 'Incompatible maintenance selector.' }

    # Match every member by its computed label. Never open a path supplied by the inventory.
    $checked = 0
    $roles = if ($portable) { 'codex','claude' } else { $Agent }
    foreach ($role in $roles) {
        $folder = LocalPath $packages[$role]
        $items = @(Get-ChildItem -LiteralPath $folder -Recurse -Force -ErrorAction Stop)
        foreach ($item in $items) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked maintenance member.' }
            if ($item.PSIsContainer) { continue }
            $key = [IO.Path]::Combine($originalRoots[$role],[IO.Path]::GetRelativePath($folder,$item.FullName))
            if (!$inventory.files.ContainsKey($key)) { throw 'Maintenance package membership changed.' }
            CheckHash $item.FullName $inventory.files[$key]
            $checked++
        }
        $manifest = Get-Content -LiteralPath (Join-Path $folder 'void-package.json') -Raw | ConvertFrom-Json -AsHashtable
        if ($manifest.agentId -cne $role -or $manifest.profileId -cne $selection.profileId -or
            $manifest.profileRevision -cne $selection.profileRevision -or 'worktree-closure' -in $manifest.capabilities.id) {
            throw 'Ineligible maintenance adapter.'
        }
    }
    $expected = if ($portable) { $inventory.files.Count } else {
        @($inventory.files.Keys | Where-Object { $_.StartsWith($packages[$Agent] + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) }).Count
    }
    if (!$checked -or $checked -ne $expected) { throw 'Maintenance package membership changed.' }
    $package = LocalPath $packages[$Agent]
    $scripts = Join-Path $package 'project-binding/scripts'
    $binding = InvokeNative (Join-Path $scripts 'resolve-project-binding.ps1') @{ RepositoryPath = $root; BindingsPath = $bindings } | ConvertFrom-Json
    if ($binding.status -cne 'bound' -or $binding.profileId -cne $selection.profileId -or $binding.profileRevision -cne $selection.profileRevision) {
        throw 'Maintenance binding does not match the selected profile.'
    }
    $boundConfiguration = LocalPath (Join-Path $root $binding.authority.documentationTrackingConfiguration)
    $guide = LocalPath (Join-Path $root $binding.authority.documentationTrackingGuide)
    if ($boundConfiguration -cne $configuration -or -not (Test-Path -LiteralPath $guide -PathType Leaf)) { throw 'Maintenance tracking routes do not match the selected scope.' }
    $context = @{ entrypoint = $PSCommandPath; repositoryRoot = $root; bindingsPath = $bindings; packageRoot = $package; configuration = $configuration; guide = $guide }
    if ($Action -eq 'check-docs') {
        InvokeNative (Join-Path $scripts 'checkdocs.ps1') @{ RepositoryPath = $root; ConfigPath = $configuration; TrackingOnly = $true }
    } else {
        $result = if ($Action -eq 'resolve') { $binding } else {
            $parameters = @{ Action = $Action; Agent = $Agent; RepositoryPath = $root; BindingsPath = $bindings; Json = $true }
            if ($Name) { $parameters.Name = $Name }
            InvokeNative (Join-Path $scripts 'skills.ps1') $parameters | ConvertFrom-Json
        }
        $result | Add-Member -NotePropertyName maintenanceContext -NotePropertyValue $context
        $result | ConvertTo-Json -Depth 25
    }
    exit 0
} catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json -Depth 5
    exit 1
}
