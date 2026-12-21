<#
Read-only installation status. Prints one compact JSON object; it never creates, changes or removes anything.

  vaw.ps1 installation status [-InfrastructureRoot <root>] [-ActivationPath <file>] [-Detail <section>] [-IfNotChanged <etag>]

Without a path it follows the local selection (installations/installation.json or the legacy selector) from this checkout, or from the
installed package that contains this script. -Detail returns one section in full (references, packages,
registry, tree). -IfNotChanged returns {"unchanged":true} when the brief has the same etag.

Exit codes: 0 ok, 10 warnings only, 11 errors, 4 no selection configured, 12 this checkout is not the
active root, 13 maintenance window paused or failed, 1 the tool itself failed.
Full-package hashing is deliberately not done here (it costs seconds per call); the inventory file hash is.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('status')][string]$Action,
    [string]$InfrastructureRoot,
    [string]$ActivationPath,
    [ValidateSet('references', 'packages', 'registry', 'tree')][string]$Detail,
    [ValidateLength(16, 16)][string]$IfNotChanged,
    [switch]$IncludeSelection
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function ToJson($Value) { ConvertTo-Json -InputObject $Value -Compress -Depth 8 }
function Send($Value, [int]$Code) { Write-Output (ToJson $Value); exit $Code }
function PlainPath([string]$Value) {
    $path = [IO.Path]::GetFullPath($Value)
    for ($cursor = $path; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Installation status cannot traverse reparse points.' }
    }
    return $path
}
function ReadJson([string]$Path) { Get-Content -LiteralPath (PlainPath $Path) -Raw | ConvertFrom-Json -AsHashtable }
function FileSha([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Short([string]$Value, [int]$Length = 7) { if ($Value -and $Value.Length -gt $Length) { $Value.Substring(0, $Length) } else { $Value } }
function CollectPaths($Node, [string]$Key, $Out, [bool]$Top) {
    if ($Node -is [string]) {
        if ($Node -match '^[A-Za-z]:\\') { $Out.Add([pscustomobject]@{ key = $Key; path = $Node }) }
    }
    elseif ($Node -is [System.Collections.IDictionary]) {
        foreach ($name in @($Node.Keys)) {
            if ($Top -and $name -eq 'packages') { continue }   # reported separately
            CollectPaths $Node[$name] $(if ($Key) { "$Key.$name" } else { [string]$name }) $Out $false
        }
    }
    elseif ($Node -is [System.Collections.IEnumerable]) {
        $index = 0
        foreach ($item in $Node) { CollectPaths $item "$Key[$index]" $Out $false; $index++ }
    }
}
# Not named "Git": a function of that name would shadow git.exe and recurse forever.
function ReadGit([string]$Root, [string[]]$Arguments) {
    $previous = $env:GIT_OPTIONAL_LOCKS; $env:GIT_OPTIONAL_LOCKS = '0'
    try { $output = @(& git -C $Root @Arguments 2>$null); if ($LASTEXITCODE -ne 0) { return $null }; return , $output }
    catch { return $null }
    finally { if ($null -eq $previous) { Remove-Item Env:GIT_OPTIONAL_LOCKS -ErrorAction SilentlyContinue } else { $env:GIT_OPTIONAL_LOCKS = $previous } }
}

try {
    # --- locate the selection
    $here = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')).TrimEnd('\', '/')
    $isSource = Test-Path -LiteralPath (Join-Path $here 'version.json') -PathType Leaf
    $storageRoot = if ($isSource) { $here } else { Join-Path $PSScriptRoot 'runtime' }
    $storageReader = Join-Path $storageRoot 'src/VoidAgent.Filesystem/Storage.ps1'
    if (Test-Path -LiteralPath $storageReader -PathType Leaf) { . $storageReader }
    else {
        # A copied legacy status script can still report retained and bare contexts.
        function Get-VawStateDirectory([string]$Root, [string]$Kind) {
            if ($Kind -ne 'Selection' -or (Test-Path -LiteralPath (Join-Path $Root 'installations/installation.json')) -or
                (Test-Path -LiteralPath (Join-Path $Root 'installations/maintenance-window.json'))) {
                throw 'A full storage reader is required to inspect this installation.'
            }
            Join-Path $Root '.local'
        }
    }
    $activation = $null; $contextRoot = $null
    if ($ActivationPath) { $activation = PlainPath $ActivationPath }
    else {
        $starts = [System.Collections.Generic.List[string]]::new()
        if ($InfrastructureRoot) { $starts.Add($InfrastructureRoot) }
        else {
            $starts.Add($here)
            $cursor = $PSScriptRoot
            for ($i = 0; $i -lt 12 -and $cursor; $i++) { $cursor = [IO.Path]::GetDirectoryName($cursor); if ($cursor) { $starts.Add($cursor) } }
        }
        foreach ($start in $starts) {
            $candidate = Join-Path (Get-VawStateDirectory $start Selection) 'installation.json'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $contextRoot = [IO.Path]::GetFullPath($start).TrimEnd('\', '/')
                $context = ReadJson $candidate
                if ($context.schemaVersion -ne 1 -or -not $context.activationPath) { throw 'Unsupported installation context.' }
                $activation = if ([IO.Path]::IsPathRooted($context.activationPath)) { PlainPath $context.activationPath } else { PlainPath (Join-Path $contextRoot $context.activationPath) }
                break
            }
        }
    }
    if (-not $activation) {
        Send ([ordered]@{ status = 'unconfigured'; hint = 'No installation selection found; this is not evidence of corruption. Do not create one automatically.' }) 4
    }

    $act = ReadJson $activation
    $activeRoot = ([IO.Path]::GetFullPath([string]$act.infrastructureRoot)).TrimEnd('\', '/')
    $copy = $isSource -and -not $InfrastructureRoot -and -not $ActivationPath -and -not $here.Equals($activeRoot, [StringComparison]::OrdinalIgnoreCase)
    $issues = [System.Collections.Generic.List[object]]::new()
    function Issue([string]$Code, [string]$Severity, [string]$Hint) { $issues.Add([ordered]@{ code = $Code; severity = $Severity; hint = $Hint }) }

    # --- packages
    $packageList = @($act['packages'] | Where-Object { $_ })
    $packageMissing = @($packageList | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Container) })
    $inventory = 'none'
    if ($act.ContainsKey('packageInventoryPath') -and $act.ContainsKey('packageInventorySha256')) {
        $inventory = if (-not (Test-Path -LiteralPath $act.packageInventoryPath -PathType Leaf)) { 'missing' }
                     elseif ((FileSha $act.packageInventoryPath) -ceq [string]$act.packageInventorySha256) { 'ok' } else { 'changed' }
    }
    if ($packageMissing.Count) { Issue 'package_missing' 'error' "$($packageMissing.Count) selected package directories are absent." }
    if ($inventory -in @('missing', 'changed')) { Issue "inventory_$inventory" 'error' 'The selected package inventory is not the one the selection pins.' }

    # --- everything else the selection points at
    $found = [System.Collections.Generic.List[object]]::new()
    CollectPaths $act '' $found $true
    $unique = @($found | Group-Object { $_.path.ToLowerInvariant() } | ForEach-Object { $_.Group[0] })
    $refRows = @($unique | ForEach-Object { [ordered]@{ key = $_.key; path = $_.path; exists = [bool](Test-Path -LiteralPath $_.path) } })
    $refMissing = @($refRows | Where-Object { -not $_.exists })
    if ($refMissing.Count) { Issue 'reference_missing' 'error' "$($refMissing.Count) referenced paths are absent, first: $($refMissing[0].key)." }

    # --- registry mirrors
    $mirrorPaths = @(if ($act.ContainsKey('registryMirrors')) { $act.registryMirrors } elseif ($act.ContainsKey('bindingsPath')) { $act.bindingsPath })
    $mirrorRows = @($mirrorPaths | ForEach-Object { $exists = Test-Path -LiteralPath $_ -PathType Leaf; [ordered]@{ path = [string]$_; exists = $exists; sha256 = $(if ($exists) { Short (FileSha $_) 12 } else { $null }) } })
    $mirrorAbsent = @($mirrorRows | Where-Object { -not $_.exists })
    $mirrorIdentical = ($mirrorAbsent.Count -eq 0) -and (@($mirrorRows | ForEach-Object { $_.sha256 } | Sort-Object -Unique).Count -le 1)
    if ($mirrorAbsent.Count) { Issue 'registry_mirror_missing' 'error' "$($mirrorAbsent.Count) registry mirrors are absent." }
    elseif (-not $mirrorIdentical) { Issue 'registry_mirror_diverged' 'warning' 'The registry mirrors differ; resolution may disagree between them.' }

    # --- maintenance window and the tree the selection names
    $window = 'none'
    $windowPath = Join-Path (Get-VawStateDirectory $activeRoot Selection) 'maintenance-window.json'
    if (Test-Path -LiteralPath $windowPath -PathType Leaf) { $w = ReadJson $windowPath; $window = if ($w.ContainsKey('status')) { [string]$w.status } else { 'unknown' } }
    $inspectionOnly = $false
    $treeVersion = $null
    $versionPath = Join-Path $activeRoot 'version.json'
    if (Test-Path -LiteralPath $versionPath -PathType Leaf) { $treeVersion = [string](ReadJson $versionPath).version }
    if ($null -eq $treeVersion) { Issue 'tree_version_unreadable' 'warning' 'The active root has no readable version.json.' }
    elseif ($treeVersion -cne [string]$act.platformVersion) {
        # Only a known version mismatch is a reportable selection error. Bad
        # pointers, ambiguous storage and invalid inventories must still fail.
        if (Get-Command Get-VawGenerationContext -ErrorAction SilentlyContinue) {
            try { $inspectionOnly = (Get-VawGenerationContext $activeRoot).inspectionOnly }
            catch { if ($_.FullyQualifiedErrorId -cne 'UnsupportedVawGeneration') { throw } }
        }
        if ($inspectionOnly) {
            $null = Test-VawGenerationInventory $activeRoot $act
            Issue 'generation_inspection_only' 'warning' 'The host can inspect the pinned generation. Keep its original runtime and state together for return.'
        } else { Issue 'tree_version_differs' 'error' 'The host cannot use this platform selection.' }
    }
    $headFull = [string](ReadGit $activeRoot @('rev-parse', 'HEAD'))
    $branch = [string](ReadGit $activeRoot @('branch', '--show-current'))
    $dirty = ReadGit $activeRoot @('status', '--porcelain=v1', '-uno')
    $dirtyCount = if ($null -eq $dirty) { $null } else { @($dirty).Count }
    $source = if ($act.ContainsKey('sourceCommit')) { [string]$act.sourceCommit } else { '' }

    # --- verdict
    $errors = @($issues | Where-Object { $_.severity -eq 'error' }).Count
    $warnings = @($issues | Where-Object { $_.severity -eq 'warning' }).Count
    $state = if ($copy) { 'retained' } elseif ($window -in @('paused', 'failed')) { 'paused' } elseif ($errors) { 'error' } elseif ($warnings) { 'warning' } else { 'ok' }
    $exitCode = @{ retained = 12; paused = 13; error = 11; warning = 10; ok = 0 }[$state]

    # --- optional full section
    if ($Detail) {
        $section = switch ($Detail) {
            'references' { $refRows }
            'packages'   { @($packageList | ForEach-Object { [ordered]@{ path = [string]$_; exists = [bool](Test-Path -LiteralPath $_ -PathType Container) } }) }
            'registry'   { $mirrorRows }
            'tree'       { [ordered]@{ root = $activeRoot; version = $treeVersion; head = $headFull; branch = $branch; dirtyTrackedFiles = $dirtyCount; generationSource = $source; sameAsGeneration = [bool]($headFull -and $headFull -ceq $source) } }
        }
        Send ([ordered]@{ section = $Detail; items = $section }) $exitCode
    }

    $brief = [ordered]@{
        status     = $state
        inspectionOnly = $inspectionOnly
        platform   = [string]$act.platformVersion
        generation = $(if ($act.ContainsKey('artifactEdition')) { [string]$act.artifactEdition } else { $null })
        source     = Short $source
        root       = $activeRoot
        revisions  = [ordered]@{ profile = [string]$act.profileRevision; workplace = [string]$act.workplaceRevision }
        packages   = [ordered]@{ count = $packageList.Count; missing = $packageMissing.Count; inventory = $inventory }
        references = [ordered]@{ total = $refRows.Count; missing = $refMissing.Count }
        registry   = [ordered]@{ mirrors = $mirrorRows.Count; identical = $mirrorIdentical }
        window     = $window
        tree       = [ordered]@{ version = $treeVersion; head = Short $headFull; branch = $branch; dirty = $(if ($null -eq $dirtyCount) { $null } else { $dirtyCount -gt 0 }); sameAsGeneration = [bool]($headFull -and $headFull -ceq $source) }
        issues     = @($issues)
    }
    if ($copy) { $brief['note'] = 'This checkout is not the active root; nothing here is active.' }
    if ($IncludeSelection) { $brief['activationPath'] = $activation }
    $bytes = [Text.Encoding]::UTF8.GetBytes((ToJson $brief))
    $etag = ([BitConverter]::ToString([Security.Cryptography.SHA256]::HashData($bytes)).Replace('-', '').ToLowerInvariant()).Substring(0, 16)
    if ($IfNotChanged -and $IfNotChanged -ceq $etag) { Send ([ordered]@{ unchanged = $true; etag = $etag }) $exitCode }
    $brief['etag'] = $etag
    Send $brief $exitCode
}
catch {
    Send ([ordered]@{ status = 'tool_error'; message = $_.Exception.Message }) 1
}
