# Select a single state family. Never let a second copy silently shadow a live authority.
function Get-VawStateDirectory {
    param([Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][ValidateSet('Registry','Project','Selection')][string]$Kind)
    if (![IO.Path]::IsPathFullyQualified($Root)) { throw 'State requires an absolute root.' }
    $base = [IO.Path]::GetFullPath($Root)
    $legacy = Join-Path $base '.local'
    switch ($Kind) {
        Registry  { $next=Join-Path $base 'registry'; $anchor='activations.json' }
        Project   { $next=Join-Path $base 'state'; $anchor='activation.json' }
        Selection { $next=Join-Path $base 'installations'; $anchor='installation.json' }
    }
    $old = Test-Path -LiteralPath (Join-Path $legacy $anchor) -ErrorAction Stop
    $new = Test-Path -LiteralPath (Join-Path $next $anchor) -ErrorAction Stop
    if ($Kind -eq 'Selection') {
        # A maintenance hold can predate the selector or outlive it.
        $old = $old -or (Test-Path -LiteralPath (Join-Path $legacy 'maintenance-window.json'))
        $new = $new -or (Test-Path -LiteralPath (Join-Path $next 'maintenance-window.json'))
    }
    if ($old -and $new) { throw "Conflicting $Kind state in '$base'. Reconcile authorities before use." }
    if ($Kind -eq 'Project') {
        foreach ($folder in $legacy,$next) {
            if ((Test-Path -LiteralPath (Join-Path $folder 'project-setup.json')) -and
                !(Test-Path -LiteralPath (Join-Path $folder $anchor))) { throw "Orphan setup receipt in '$folder'." }
        }
    }
    if ($old) { return $legacy }
    return $next
}

function Get-VawProjectState([string]$Root) {
    Get-VawStateDirectory -Root (Join-Path $Root '.governance') -Kind Project
}

# This is only a routing hint. A broken or incomplete declaration still cannot
# be promoted to a standalone product. Workplace validates the actual Git tree.
function Test-VawWorkspaceDeclaration([string]$Root) {
    if (Test-Path -LiteralPath (Join-Path $Root 'workplace.json') -ErrorAction Stop) { return $true }
    $manifest = Join-Path $Root 'composition.json'
    if (!(Test-Path -LiteralPath $manifest -ErrorAction Stop)) { return $false }
    $file = Get-Item -LiteralPath $manifest -Force -ErrorAction Stop
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $file.Length -gt 256KB) {
        return $true
    }
    return [IO.File]::ReadAllText($manifest) -match '"layout"\s*:\s*"workspace-root"'
}

function Assert-VawNoRootMigration([string]$Root) {
    if (Test-Path -LiteralPath (Join-Path $Root '.governance/state/root-migration/pending.json') -ErrorAction Stop) {
        throw 'Finish or recover the pending workspace root migration before changing this installation.'
    }
}

function Assert-PlainGenerationPath([string]$Path) {
    for ($part=$Path; $part; $part=[IO.Path]::GetDirectoryName($part)) {
        if ([IO.File]::GetAttributes($part) -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Linked generation files are unsupported.'
        }
    }
}

function Read-VawGenerationRecord([string]$Path) {
    # Reject duplicate top-level selectors before a JSON conversion can
    # silently choose the last value and admit a different generation.
    Assert-PlainGenerationPath $Path
    $text = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
    $document = [Text.Json.JsonDocument]::Parse($text)
    try {
        if ($document.RootElement.ValueKind -ne 'Object') { throw 'Expected a generation record.' }
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $document.RootElement.EnumerateObject()) {
            if (!$names.Add($property.Name)) { throw 'Ambiguous generation record.' }
        }
    } finally { $document.Dispose() }
    $text | ConvertFrom-Json -AsHashtable -Depth 64
}

# Qualify each inspection pair separately. Compatibility is not transitive
# and never grants a writer access to another generation.
function Get-VawGenerationContext([string]$Root) {
    $context = @{inspectionOnly=$false; hostVersion=$null; selectedVersion=$null}
    $selector = Join-Path (Get-VawStateDirectory $Root Selection) 'installation.json'
    if (!(Test-Path -LiteralPath $selector -PathType Leaf)) { return $context }
    $version = (Read-VawGenerationRecord (Join-Path $Root 'version.json'))['version']
    $pointer = Read-VawGenerationRecord $selector
    if ($pointer.schemaVersion -ne 1 -or !$pointer.activationPath) { throw 'Unsupported installation context.' }
    $file = [IO.Path]::GetFullPath($pointer.activationPath, $Root)
    $active = Read-VawGenerationRecord $file
    $context.hostVersion = $version
    $context.selectedVersion = $active['platformVersion']
    if ($version -isnot [string] -or !$version -or $context.selectedVersion -isnot [string] -or !$context.selectedVersion) {
        throw 'Missing or invalid host or selected platform version.'
    }
    if ($version.Equals($context.selectedVersion)) { return $context }
    $compatible = ($version.Equals('0.17.0.0') -and $context.selectedVersion.Equals('0.16.0.0')) -or
                  ($version.Equals('1.0.0.0') -and $context.selectedVersion.Equals('0.17.0.0'))
    if (!$compatible) {
        throw [Management.Automation.ErrorRecord]::new(
            [NotSupportedException]::new('Unsupported host and selected platform versions.'),
            'UnsupportedVawGeneration', [Management.Automation.ErrorCategory]::InvalidData, $Root)
    }
    if (![string]::Equals($active['infrastructureRoot'],[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root)),[StringComparison]::OrdinalIgnoreCase) -or
        ![string]::Equals($file,(Join-Path (Get-VawProjectState $active.workplacePath) 'activation.json'),[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Mismatched generation owner or selection path.'
    }
    $context.inspectionOnly = $true
    $context.activationPath = $file
    return $context
}

function Test-VawMaintenanceHold([string]$Root) {
    # A window can exist without a selector. Only a completed window admits work.
    $file = Join-Path (Get-VawStateDirectory $Root Selection) 'maintenance-window.json'
    if (!(Test-Path -LiteralPath $file -ErrorAction Stop)) { return $false }
    Assert-PlainGenerationPath $file
    $document = [Text.Json.JsonDocument]::Parse([IO.File]::ReadAllText($file))
    try {
        $states = @($document.RootElement.EnumerateObject() | Where-Object Name -EQ 'status')
        return $states.Count -ne 1 -or $states[0].Name -cne 'status' -or
            $states[0].Value.ValueKind -ne 'String' -or $states[0].Value.GetString() -cne 'completed'
    } finally { $document.Dispose() }
}

function Assert-VawWritableGeneration([string]$Root, [switch]$RestrictOnly) {
    if ((Get-VawGenerationContext $Root).inspectionOnly) {
        throw 'The selected generation is available for inspection only.'
    }
    if (!$RestrictOnly -and (Test-VawMaintenanceHold $Root)) {
        throw 'VAW maintenance is paused. Keep the installation closed until maintenance completes.'
    }
}

# An inventory contains the original absolute names. Validate its original
# digest first, then compare names relative to a single pinned edition.
# No original path from the inventory is opened or used as an authority.
function Test-VawGenerationInventory {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][hashtable]$Selection,
          [switch]$Full)
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $edition = $Selection.artifactEdition
    $mode = Get-VawGenerationContext $Root
    if ($edition -cnotmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*$' -or
        $mode.selectedVersion -cnotin '0.16.0.0','0.17.0.0' -or !$mode.selectedVersion.Equals($Selection.platformVersion) -or
        ![string]::Equals([IO.Path]::GetFullPath($Selection.infrastructureRoot),[IO.Path]::GetFullPath($Root),$comparison)) {
        throw 'The selected generation has a different owner, edition or platform.'
    }
    $generation = Join-Path (Get-VawStateDirectory $Root Selection) "deployments/$edition"
    $file = Join-Path $generation 'package-inventory.json'
    if (![string]::Equals($file,$Selection.packageInventoryPath,$comparison)) { throw 'Unexpected package inventory location.' }
    Assert-PlainGenerationPath $file
    $bytes = [IO.File]::ReadAllBytes($file)
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ine $Selection.packageInventorySha256) {
        throw 'The package inventory differs from the selected hash.'
    }
    $inventory = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xfeff) | ConvertFrom-Json -AsHashtable -Depth 64
    $roots = @($Selection.packages)
    if (!$roots.Count -or $roots.Count -ne $inventory.roots.Count -or !$inventory.files.Count) { throw 'Incomplete package inventory.' }
    $original = @{}
    $source = $null
    foreach ($path in $inventory.roots) {
        if (![IO.Path]::IsPathFullyQualified($path) -or [IO.Path]::GetFullPath($path) -cne $path) { throw 'Invalid original package root.' }
        $dir = [IO.Directory]::GetParent($path).Parent
        if ($dir.Name -cne 'packages' -or $dir.Parent.Name -cne $edition -or $dir.Parent.Parent.Name -cne 'deployments' -or
            $dir.Parent.Parent.Parent.Name -cnotin '.local','installations') { throw 'Invalid package edition in inventory.' }
        if (!$source) { $source = $dir.Parent.FullName }
        if (!$source.Equals($dir.Parent.FullName,$comparison)) { throw 'Mixed source generations.' }
        $relative = [IO.Path]::GetRelativePath($source,$path)
        $original.Add((Join-Path $generation $relative),$path)
    }
    $checked = 0
    $workplace = $null
    foreach ($path in $roots) {
        if (!$original.ContainsKey($path)) { throw 'Unexpected or repeated selected package root.' }
        $sourceRoot = $original[$path]
        $original.Remove($path)
        $manifest = Join-Path $path 'void-package.json'
        Assert-PlainGenerationPath $manifest
        $manifestBytes = [IO.File]::ReadAllBytes($manifest)
        $manifestKey = Join-Path $sourceRoot 'void-package.json'
        if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($manifestBytes)) -ine $inventory.files[$manifestKey]) {
            throw 'Manifest differs from the pinned inventory.'
        }
        $package = [Text.Encoding]::UTF8.GetString($manifestBytes).TrimStart([char]0xfeff) | ConvertFrom-Json -AsHashtable -Depth 48
        if (!$workplace) { $workplace=$package.workplace.id }
        if (!$workplace -or $package.workplace.id -cne $workplace -or
            ($Selection['workplaceId'] -and $workplace -cne $Selection.workplaceId) -or
            $package.workplace.revision -cne $Selection.workplaceRevision -or
            !$mode.selectedVersion.Equals($package.platformVersion) -or $package.profileRevision -cne $Selection.profileRevision -or
            $package.profileId -cne [IO.Directory]::GetParent($path).Name -or $package.agentId -cne [IO.Path]::GetFileName($path) -or
            $package.agentId -cnotin 'codex','claude' -or 'worktree-closure' -in $package.capabilities.id) {
            throw 'Invalid or retired package in the selected generation.'
        }
        if (!$Full) { $checked++; continue }
        $items = Get-ChildItem -LiteralPath $path -Recurse -Force
        foreach ($item in $items) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked package item.' }
            if ($item.PSIsContainer) { continue }
            $key = Join-Path $sourceRoot ([IO.Path]::GetRelativePath($path,$item.FullName))
            if ((Get-FileHash -LiteralPath $item.FullName).Hash -ine $inventory.files[$key]) { throw 'Package file differs from the pinned inventory.' }
            $checked++
        }
    }
    if ($Full -and $checked -ne $inventory.files.Count) { throw 'The package file set differs from the pinned inventory.' }
    return @{workplaceId=$workplace; count=$roots.Count; files=$checked; full=[bool]$Full}
}

function Test-VawStandaloneGeneration {
    # The original offline return preflight reads 0.16 on both sides.
    param([string]$Project, [ValidateSet('0.16.0.0','0.17.0.0')][string]$SelectedVersion='0.16.0.0')
    $state = Get-VawProjectState $Project
    $receiptPath = Join-Path $state 'project-setup.json'
    Assert-PlainGenerationPath $receiptPath
    $receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable -Depth 64
    if ($receipt.status -cne 'completed' -or !$receipt.adapters.Count) { throw 'Incomplete adapter receipt.' }
    foreach ($role in $receipt.adapters.Keys) {
        $adapter = $receipt.adapters[$role]
        if (![IO.Path]::IsPathFullyQualified($adapter.destinationRoot)) { throw 'Expected an absolute adapter destination.' }
        $root = [IO.Path]::GetFullPath($adapter.destinationRoot)
        $relative = [IO.Path]::GetRelativePath((Join-Path $state 'packages'),$root)
        if ($role -cnotin 'claude','codex' -or $adapter.status -cne 'validated' -or
            [IO.Path]::IsPathRooted($relative) -or $relative.StartsWith('..') -or [IO.Path]::GetFileName($root) -cne $role) {
            throw 'Unexpected standalone adapter destination or status.'
        }
        $file = Join-Path $root 'void-package.json'
        Assert-PlainGenerationPath $file
        $manifest = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable -Depth 64
        if ($manifest.agentId -cne $role -or $manifest.profileId -cne $receipt.profileId -or
            $manifest.profileRevision -cne $receipt.profileRevision -or !$SelectedVersion.Equals($manifest.platformVersion) -or
            'worktree-closure' -in $manifest.capabilities.id -or
            (Compare-Object @($manifest.capabilities.id) @($adapter.capabilityIds) -CaseSensitive) -or
            (Compare-Object @($manifest.skills) @($adapter.skills) -CaseSensitive)) {
            throw 'Standalone package differs from its selected adapter receipt.'
        }
    }
    return @{count=$receipt.adapters.Count; full=$false}
}
