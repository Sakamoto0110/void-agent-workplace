#Requires -Version 7.3
# Resolve authority from local activation records. Never consult the database
# being created, repaired or replaced to choose a target or grant access.
function Resolve-VawDatabasePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RuntimeRoot,
        [string]$InstallationId = 'global',
        [string]$ProjectRoot
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $idPattern = '\A[a-z0-9][a-z0-9._-]{0,79}\z'
    $namePattern = '\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z'
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }

    function Get-CanonicalLocation($Path) {
        if ($Path -isnot [string] -or ![IO.Path]::IsPathFullyQualified($Path) -or
            $Path -match '(^|[\\/])\.{1,2}([\\/]|$)' -or
            ($IsWindows -and ($Path -notmatch '^[a-z]:[\\/]' -or $Path.Substring(2) -match '[:~]|[. ]([\\/]|$)'))) {
            throw 'Expected an absolute local path without traversal or aliases.'
        }
        [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    }

    function Test-OrdinaryLocation([string]$Path, [switch]$Directory) {
        $chain = [Collections.Generic.Stack[string]]::new()
        for ($part = $Path; $part; $part = [IO.Path]::GetDirectoryName($part)) { $chain.Push($part) }
        foreach ($part in $chain) {
            try { $flags = [IO.File]::GetAttributes($part) }
            catch [IO.FileNotFoundException] { return $false }
            catch [IO.DirectoryNotFoundException] { return $false }
            if (($flags -band [IO.FileAttributes]::ReparsePoint) -or
                [bool]($flags -band [IO.FileAttributes]::Directory) -ne ($part -cne $Path -or $Directory)) {
                throw 'Linked or unexpected filesystem entry in a database route.'
            }
        }
        if (!$Directory -and (Get-Item -LiteralPath $Path -Force).LinkType) {
            throw 'Linked files cannot establish a database route.'
        }
        return $true
    }

    function Read-RouteMap([string]$Path, [switch]$Optional) {
        if (!(Test-OrdinaryLocation $Path)) {
            if ($Optional) { return }
            throw "Missing database routing record: $([IO.Path]::GetFileName($Path))"
        }
        $text = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
        $options = [Text.Json.JsonDocumentOptions]::new()
        if ($options.PSObject.Properties['AllowDuplicateProperties']) { $options.AllowDuplicateProperties = $false }
        $document = [Text.Json.JsonDocument]::Parse($text, $options)
        try {
            if ($document.RootElement.ValueKind -ne 'Object') { throw 'Expected a routing object.' }
            ConvertFrom-Json -InputObject $text -AsHashtable
        } finally { $document.Dispose() }
    }

    $runtime = Get-CanonicalLocation $RuntimeRoot
    if (!(Test-OrdinaryLocation (Join-Path $runtime 'vaw.ps1')) -or
        (Read-RouteMap (Join-Path $runtime 'version.json'))['productId'] -cne 'void-agent-workplace') {
        throw 'The supplied root is not a VAW installation.'
    }
    $index = Read-RouteMap (Join-Path $runtime 'registry/activations.json') -Optional
    if ($null -eq $index) { $index = @{schemaVersion=1; activations=@{}} }
    if ($index['schemaVersion'] -ne 1 -or $index['activations'] -isnot [Collections.IDictionary]) {
        throw 'Unsupported activation registry.'
    }
    $records = [ordered]@{}
    $roots = @{}
    $origins = @{}
    foreach ($id in ($index.activations.psbase.Keys | Sort-Object -CaseSensitive)) {
        $entry = $index.activations[$id]
        if ($id -cnotmatch $idPattern -or $id -ceq 'global' -or $entry -isnot [Collections.IDictionary] -or
            $entry['type'] -cnotin 'workspace','project' -or
            ($entry.Contains('deleted') -and $entry['deleted'] -isnot [bool])) { throw 'Invalid registration.' }
        if ($entry['deleted']) { continue }
        $file = Get-CanonicalLocation $entry['activationPath']
        $root = [IO.Path]::GetFullPath([IO.Path]::Combine($file, '../../..'))
        $origin = $entry['governanceId']
        if (!$file.Equals((Join-Path $root '.governance/state/activation.json'), $comparison) -or
            $origin -isnot [string] -or $origin -cnotmatch '\A[a-f0-9]{32}\z' -or $origin -eq ('0' * 32) -or
            $origins.ContainsKey($origin) -or $roots.ContainsKey($root) -or $root -eq $runtime) {
            throw "Ambiguous or unverified registration '$id'."
        }
        $roots[$root] = $id
        $origins[$origin] = $id
        $records[$id] = @{ id=$id; kind=$entry.type; root=$root; file=$file; origin=$origin
            entry=$entry; parentId=$null; namespace=$null; members=@() }
    }

    # A direct child cannot provision a second database. Membership must also
    # match the workspace declaration or an explicit manual registration.
    foreach ($row in $records.Values) {
        for ($parent = [IO.Path]::GetDirectoryName($row.root); $parent; $parent = [IO.Path]::GetDirectoryName($parent)) {
            if (!$roots.ContainsKey($parent)) { continue }
            $owner = $records[$roots[$parent]]
            if ($owner.kind -ne 'workspace' -or $row.kind -ne 'project' -or
                $parent -ne [IO.Path]::GetDirectoryName($row.root) -or [IO.Path]::GetFileName($row.root) -eq '.governance') {
                throw "Invalid nested registration '$($row.id)'."
            }
            $row.parentId = $owner.id
            $owner.members += $row
        }
        if ($row.entry.Contains('workspaceId') -and $row.entry['workspaceId'] -cne $row.parentId) {
            throw "Workspace owner mismatch for '$($row.id)'."
        }
    }
    $globalPlan = $InstallationId -ceq 'global'
    if ($globalPlan -and $PSBoundParameters.ContainsKey('ProjectRoot')) {
        throw 'Artifact history cannot enter the machine router.'
    }
    if (!$globalPlan) {
        $target = $records[$InstallationId]
        if (!$target -or $target.id -cne $InstallationId) { throw 'Unknown database installation.' }
        if ($target.parentId) { throw "Use the database of workspace '$($target.parentId)'." }
    }
    $selected = if ($globalPlan) { $records.Values } else { @($target) + $target.members }
    foreach ($row in $selected) {
        if ($row.entry.Contains('deletionId')) { throw "Pending removal of '$($row.id)'." }
        $state = Read-RouteMap $row.file
        $marker = Read-RouteMap (Join-Path $row.root '.governance/state/governance-origin.json')
        $field = if ($row.kind -ceq 'workspace') { 'workplacePath' } else { 'projectPath' }
        if ($state['schemaVersion'] -ne 1 -or $state['id'] -cne $row.id -or $state['type'] -cne $row.kind -or
            !(Get-CanonicalLocation $state['infrastructureRoot']).Equals($runtime, $comparison) -or
            !(Get-CanonicalLocation $state[$field]).Equals($row.root, $comparison) -or
            $marker['id'] -cne $row.id -or $marker['governanceId'] -cne $row.origin) {
            throw "Activation or governance proof mismatch for '$($row.id)'."
        }
        if ($row.kind -ceq 'project') {
            $identity = Read-RouteMap (Join-Path $row.root '.governance/profile.json')
            if ($identity['schemaVersion'] -ne 1 -or $identity['id'] -cne $row.id -or
                $identity['profileId'] -cnotmatch $idPattern -or
                !(Get-CanonicalLocation $identity['infrastructureRoot']).Equals($runtime, $comparison)) {
                throw "Project locator mismatch for '$($row.id)'."
            }
            $row.namespace = $identity.profileId
        } elseif ($state.Contains('workplaceId')) {
            $row.namespace = $state.workplaceId
            if ($row.namespace -cnotmatch $idPattern) { throw 'Invalid workplace identity.' }
        }
    }
    foreach ($row in $selected) {
        if ($row.kind -ne 'workspace') { continue }
        $declared = @{}
        if ($row.namespace) {
            $definition = Read-RouteMap (Join-Path $row.root ".governance/workplaces/$($row.namespace)/workplace.json")
            if ($definition['id'] -cne $row.namespace -or $definition['members'] -isnot [array]) {
                throw 'Invalid workspace definition.'
            }
            foreach ($member in $definition.members) {
                $key = $member['profileId']
                if ($key -cnotmatch $idPattern -or $declared.ContainsKey($key)) { throw 'Invalid or duplicate workspace member.' }
                $declared[$key] = $true
            }
        }
        foreach ($child in $row.members) {
            if ($declared.ContainsKey($child.namespace)) { $declared.Remove($child.namespace) }
            elseif ($child.entry['workspaceId'] -cne $row.id) { throw "Unverified member '$($child.id)'." }
        }
        if ($declared.Count) { throw 'Workspace membership is incomplete.' }
    }
    if ($globalPlan) {
        $directory = Join-Path $runtime 'databases'
        $null = Test-OrdinaryLocation $directory -Directory
        $routes = @(foreach ($row in $records.Values) {
            [ordered]@{id=$row.id; kind=$row.kind; parentId=$row.parentId; governanceId=$row.origin}
        })
        return [pscustomobject]@{directory=$directory; definition=[ordered]@{kind='global'; id='global'; scopes=@()}
            routes=$routes; warnings=@()}
    }

    # Bind a namespace only when a local manifest or checker identifies it.
    # Checker paths are assertions, never a source of filesystem authority.
    $scopes = [ordered]@{}
    $checks = @{}
    $warnings = [Collections.Generic.List[string]]::new()
    foreach ($row in $selected) {
        $folder = $row.root
        $rule = $null
        if ($row.kind -eq 'workspace') {
            $folder = Join-Path $folder '.governance'
            if ($row.namespace) {
                $rule = Read-RouteMap (Join-Path $folder "workplaces/$($row.namespace)/docs/governance/checkdocs.json") -Optional
            }
        } else {
            $checker = if ($row.parentId) { 'scripts/checkdocs.workspace.json' } else { 'scripts/checkdocs.json' }
            $rule = Read-RouteMap (Join-Path $folder $checker) -Optional
        }
        $manifest = Read-RouteMap (Join-Path $folder 'docs/search-scope.json') -Optional
        if ($null -eq $rule -and $null -eq $manifest) { continue }
        if ($null -ne $manifest) {
            if ($manifest['default'] -cne 'exclude' -or $manifest['sources'] -isnot [array]) { throw 'Invalid search scope.' }
            $key = $manifest['scope']
            $repository = $manifest['repository']
        } else {
            $key = $rule['scopeId']
            $repository = [IO.Path]::GetFileName($folder) -replace '^\.', ''
        }
        if ($key -cnotmatch $namePattern -or $repository -cnotmatch $namePattern -or $scopes.Contains($key)) {
            throw 'Invalid or duplicate document scope.'
        }
        if ($null -ne $rule) {
            if ($rule['scopeId'] -cne $key -or $key -cne $row.namespace) { throw "Incorrect checker identity for '$($row.id)'." }
            if ($rule.Contains('scopes')) { $checks[$key] = $rule.scopes }
        }
        $scopes[$key] = [ordered]@{id=$key; repository=$repository; root=$folder}
    }
    foreach ($key in $checks.Keys) {
        $seen = @{}
        foreach ($edge in $checks[$key]) {
            $peer = $edge['id']
            if ($peer -cnotmatch $namePattern -or $peer -eq $key -or $seen.ContainsKey($peer)) { throw 'Invalid checker edge.' }
            $seen[$peer] = $true
            if (!$scopes.Contains($peer)) {
                if ($edge['optional'] -eq $true) { continue }
                throw "Unregistered documentation peer '$peer'."
            }
            $leaf = [IO.Path]::GetFileName($scopes[$peer].root)
            if ($edge['path'] -ceq "../$leaf") { continue }
            # A retired grouping directory is safe to ignore only on a shared
            # checker pointing to an exact validated sibling ID and basename.
            $parts = ([string]$edge['path']).Split('/')
            if ($target.kind -ne 'workspace' -or $key -cne $target.namespace -or $parts.Length -ne 3 -or
                $parts[0] -cne '..' -or $parts[1] -cnotmatch $namePattern -or $parts[2] -cne $leaf -or
                (Test-OrdinaryLocation (Join-Path $target.root $parts[1]) -Directory)) {
                throw "Unexpected documentation route from '$key' to '$peer'."
            }
            $warnings.Add("Stale shared route to '$peer'. Using the registered member root in memory.")
        }
    }
    $directory = Join-Path $target.root '.governance/databases'
    $null = Test-OrdinaryLocation $directory -Directory
    $definition = [ordered]@{kind=$target.kind; id=$target.id; scopes=@($scopes.Values)}
    # The owner and buffer bindings above are immutable. A workspace that
    # originally had no scopes can have a separate, explicitly enrolled
    # projection. This roster is only a ceiling on access. It never reads a
    # review, creates a grant or changes the database during discovery.
    if ($target.kind -eq 'workspace' -and $target.namespace -and !$scopes.Count -and
        $target.members.Count -gt 0 -and !$PSBoundParameters.ContainsKey('ProjectRoot')) {
        # Legacy folder names and registration IDs were not constrained by
        # the search schema. Never make an optional candidate break a backup.
        $ids = @{}
        $candidate = @(foreach ($owner in $selected) {
            $leaf = [IO.Path]::GetFileName($owner.root)
            if ($leaf -cnotmatch $namePattern -or $ids.ContainsKey($owner.namespace)) { break }
            $ids[$owner.namespace] = $true
            [ordered]@{id=$owner.namespace; repository=$leaf; root=$owner.root}
        })
        if ($candidate.Count -eq $selected.Count) { $definition.workspaceDocuments = $candidate }
    }
    # Only a registered standalone owner may nominate the project root.
    # The private review has no authority to choose the namespace or folder.
    if ($target.kind -eq 'project' -and !$target.parentId -and !$scopes.Count -and
        !$PSBoundParameters.ContainsKey('ProjectRoot')) {
        $leaf = [IO.Path]::GetFileName($target.root)
        if ($leaf -cmatch $namePattern) {
            $definition.projectDocuments = @([ordered]@{id=$target.namespace; repository=$leaf; root=$target.root})
        }
    }
    # Only a completed, scoped transition establishes a Bridge identity.
    # Never invent a new UUID on repair, restore or explicit recreation.
    $catalog = Read-RouteMap (Join-Path $runtime 'mcp/bridge-scopes.json') -Optional
    $marker = Join-Path $runtime 'mcp/bridge-scoped.required'
    if ($null -eq $catalog) {
        if (Test-OrdinaryLocation $marker) { throw 'Missing Bridge scope catalog.' }
    } elseif ($catalog['schemaVersion'] -eq 2) {
        $operation = [guid]::Empty
        if (!(Test-OrdinaryLocation $marker) -or
            ![guid]::TryParseExact([IO.File]::ReadAllText($marker).Trim(), 'D', [ref]$operation) -or
            $operation -eq [guid]::Empty -or $catalog['installations'] -isnot [array]) {
            throw 'Incomplete Bridge transition.'
        }
        $seen = @{}
        foreach ($item in $catalog.installations) {
            $key = [guid]::Empty
            if ($item -isnot [Collections.IDictionary] -or $item['installationId'] -isnot [string] -or
                ![guid]::TryParseExact($item.installationId, 'D', [ref]$key) -or $key -eq [guid]::Empty -or
                $seen.ContainsKey($key) -or $origins.ContainsKey($key.ToString('N'))) {
                throw 'Invalid or duplicate Bridge installation identity.'
            }
            $seen[$key] = $true
            $location = Get-CanonicalLocation $item['root']
            if ($item['scope'] -ne $target.id -and !$location.Equals($target.root, $comparison) -and
                $item['governanceId'] -ne $target.origin) { continue }
            if ($definition.Contains('bridgeId') -or $item['scope'] -cne $target.id -or
                $item['kind'] -cne $target.kind -or !$location.Equals($target.root, $comparison) -or
                $item['governanceId'] -cne $target.origin) { throw 'Bridge installation does not match its owner.' }
            $definition.bridgeId = $item.installationId
        }
        if (!$definition.Contains('bridgeId')) { throw 'Missing Bridge registration for the local owner.' }
    } elseif ($catalog['schemaVersion'] -ne 1) { throw 'Unsupported Bridge scope catalog.' }
    $plan = [pscustomobject]@{directory=$directory; definition=$definition; routes=@(); warnings=$warnings.ToArray()}
    if ($PSBoundParameters.ContainsKey('ProjectRoot')) {
        $location = Get-CanonicalLocation $ProjectRoot
        $project = @($selected | Where-Object { $_.root.Equals($location, $comparison) })
        if ($project.Count -ne 1) { throw 'Artifact project is outside the selected installation.' }
        $plan | Add-Member -NotePropertyName project -NotePropertyValue ([ordered]@{
            id=$project[0].id; root=$project[0].root; governanceId=$project[0].origin
        })
    }
    $plan
}
