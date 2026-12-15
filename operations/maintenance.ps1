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
    if (-not $SelectionPath) { $SelectionPath = Join-Path $root '.local/maintenance/active.json' }
    $selection = Get-Content -LiteralPath (LocalPath $SelectionPath) -Raw | ConvertFrom-Json -AsHashtable
    if ($selection.schemaVersion -ne 1 -or $selection.profileId -cne 'vaw-maintenance' -or
        -not ([IO.Path]::GetFullPath($selection.repositoryRoot).TrimEnd('/','\')).Equals($root, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Maintenance selection belongs to another repository or profile.'
    }
    $bindings = LocalPath $selection.bindingsPath
    CheckHash $bindings $selection.bindingsSha256
    $package = LocalPath $selection.packages[$Agent]
    $inventoryPath = LocalPath $selection.inventoryPath
    CheckHash $inventoryPath $selection.inventorySha256
    $inventory = Get-Content -LiteralPath $inventoryPath -Raw | ConvertFrom-Json -AsHashtable
    if ($package -notin $inventory.roots) { throw 'Selected maintenance package is not qualified.' }
    $expectedFiles = @($inventory.files.Keys | Where-Object { $_.StartsWith($package + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) })
    $actualFiles = @(Get-ChildItem -LiteralPath $package -File -Recurse -Force | ForEach-Object FullName)
    if ($expectedFiles.Count -eq 0 -or @(Compare-Object $expectedFiles $actualFiles).Count) { throw 'Maintenance package membership changed.' }
    foreach ($path in $expectedFiles) { CheckHash (LocalPath $path) $inventory.files[$path] }
    $scripts = Join-Path $package 'project-binding/scripts'
    $binding = InvokeNative (Join-Path $scripts 'resolve-project-binding.ps1') @{ RepositoryPath = $root; BindingsPath = $bindings } | ConvertFrom-Json
    if ($binding.status -cne 'bound' -or $binding.profileId -cne $selection.profileId -or $binding.profileRevision -cne $selection.profileRevision) {
        throw 'Maintenance binding does not match the selected profile.'
    }
    $configuration = LocalPath (Join-Path $root $binding.authority.documentationTrackingConfiguration)
    $guide = LocalPath (Join-Path $root $binding.authority.documentationTrackingGuide)
    if ($configuration -cne (LocalPath $selection.configuration) -or -not (Test-Path -LiteralPath $guide -PathType Leaf)) { throw 'Maintenance tracking routes do not match the selected scope.' }
    CheckHash $configuration $selection.configurationSha256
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
