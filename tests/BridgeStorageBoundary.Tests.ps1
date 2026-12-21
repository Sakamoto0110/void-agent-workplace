#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Check both writers, including optional tables created only on first use.
$root = Split-Path -Parent $PSScriptRoot
$guide = Get-Content -LiteralPath (Join-Path $root 'docs/bridge-storage-boundary.md') -Raw
$documented = @([regex]::Matches($guide, '(?m)^\| `(\w+)` \|') | ForEach-Object { $_.Groups[1].Value })
$ddl = '(?i)\bCREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?((?:snapshot\.)?\w+)'
$tables = foreach ($app in 'Vaw.Bridge','Vaw.Setup') {
    foreach ($source in Get-ChildItem -LiteralPath (Join-Path $root "apps/$app") -File -Filter '*.cs') {
        foreach ($match in [regex]::Matches([IO.File]::ReadAllText($source.FullName), $ddl)) {
            $match.Groups[1].Value
        }
    }
}
$migration = [IO.File]::ReadAllText((Join-Path $root 'tools/bridge-storage/migrate.py'))
$tables += @([regex]::Matches($migration, $ddl) | ForEach-Object { $_.Groups[1].Value })
$live = @($tables | Where-Object { $_ -notlike 'snapshot.*' } | Sort-Object -Unique)
$exports = @($tables | Where-Object { $_ -like 'snapshot.*' } | Sort-Object -Unique)
$paragraph = [regex]::Match($guide, '(?s)\*\*Export\.\*\*(.*?)\r?\n\r?\n').Groups[1].Value
$projections = @([regex]::Matches($paragraph, '`(\w+)`') | ForEach-Object { "snapshot.$($_.Groups[1].Value)" })
$diff = Compare-Object ($live + $exports) ($documented + $projections) -CaseSensitive
if ($diff) { throw "Bridge table inventory differs from source: $($diff | Out-String)" }
Write-Output "Inventory passed: $($live.Count) live tables, $($exports.Count) export projections."

# In-memory fixture only. Strings below are virtual paths. No runtime is loaded.
$registry = @()
$mapping = @{}
$files = @{}
$checks = 0
function New-TestOwner($Kind, $Id, $Root, $Projects) {
    $owner = @{
        Kind = $Kind; Id = $Id; Root = $Root; Installation = [guid]::NewGuid()
        Active = $true; Allowed = $true; Members = @{}
    }
    foreach ($name in $Projects) {
        $path = if ($Kind -eq 'workspace') { "$Root/$name" } else { $Root }
        $owner.Members[$name] = @{
            Path = $path; Git = "fixture/$Id/$name"; Allowed = $true; Enabled = $true
        }
    }
    $owner
}

function New-TestStore($Owner, $Selected) {
    $routes = @{}
    foreach ($name in $Selected) { $routes[$name] = $Owner.Members[$name].Git }
    @{
        Kind = $Owner.Kind; Id = $Owner.Id; Installation = $Owner.Installation
        Schema = 1; Selected = $routes; Enabled = $true
    }
}

function Resolve-TestStore($Checkout, $Git) {
    # Model the current verified catalog. Never select by display name or invitation.
    $claims = @(foreach ($owner in $registry) {
        foreach ($member in $owner.Members.Values) {
            if ($member.Path -ceq $Checkout) { @{ Owner = $owner; Member = $member } }
        }
    })
    if ($claims.Count -ne 1) { throw 'registration' }
    $owner = $claims[0].Owner
    $entry = $claims[0].Member
    if (!$owner.Active -or !$owner.Allowed -or !$entry.Allowed) { throw 'policy' }
    if ($entry.Git -cne $Git) { throw 'binding' }
    if ($owner.Installation -isnot [guid] -or $owner.Installation -eq [guid]::Empty -or
        @($registry | Where-Object Installation -EQ $owner.Installation).Count -ne 1) { throw 'mapping' }
    $location = $mapping[$owner.Installation]
    if (!$location -or $location.Root -cne $owner.Root -or $location.Schema -ne 1) { throw 'mapping' }
    $path = "$($owner.Root)/.governance/mcp/bridge.sqlite"
    $store = $files[$path]
    if (!$store) { throw 'unavailable' }
    if ($store.Installation -ne $owner.Installation -or $store.Kind -cne $owner.Kind -or
        $store.Id -cne $owner.Id -or $store.Schema -ne $location.Schema) { throw 'identity' }
    if (!$store.Enabled -or !$entry.Enabled) { throw 'policy' }
    if ($Git -cnotin $store.Selected.Values) { throw 'invitation' }
    foreach ($name in $store.Selected.Keys) {
        $member = $owner.Members[$name]
        if (!$member -or $member.Git -cne $store.Selected[$name]) { throw 'membership' }
        if (!$member.Allowed -or !$member.Enabled) { throw 'policy' }
    }
    $path
}

function Assert-Route($Checkout, $Git, $Expected) {
    try { $result = Resolve-TestStore $Checkout $Git }
    catch { $result = $_.Exception.Message }
    if ($result -cne $Expected) { throw "$Checkout expected '$Expected', got '$result'." }
    $script:checks++
}

$names = 'Engine','Editor','CLI','Studio'
$workspace = New-TestOwner workspace team '/first' $names
$solo = New-TestOwner project independent '/solo/Engine' @('Engine')
$registry = @($workspace, $solo)
$mapping[$workspace.Installation] = @{ Root = $workspace.Root; Schema = 1 }
$mapping[$solo.Installation] = @{ Root = $solo.Root; Schema = 1 }
$first = '/first/.governance/mcp/bridge.sqlite'
$other = '/solo/Engine/.governance/mcp/bridge.sqlite'
$files[$first] = New-TestStore $workspace $names
$files[$other] = New-TestStore $solo @('Engine')
foreach ($name in $names) { Assert-Route "/first/$name" "fixture/team/$name" $first }
Assert-Route /solo/Engine fixture/independent/Engine $other
Assert-Route /first/Engine fixture/independent/Engine binding

# An authorized subset must neither expand to the workspace nor shrink on revocation.
$files[$first] = New-TestStore $workspace @('Engine','Editor')
Assert-Route /first/Engine fixture/team/Engine $first
Assert-Route /first/Studio fixture/team/Studio invitation
$workspace.Members.Editor.Enabled = $false
Assert-Route /first/Engine fixture/team/Engine policy
$workspace.Members.Editor.Enabled = $true
$workspace.Members.Editor.Allowed = $false
Assert-Route /first/Engine fixture/team/Engine policy
$workspace.Members.Editor.Allowed = $true
$workspace.Members.Editor.Git = 'fixture/other/Editor'
Assert-Route /first/Engine fixture/team/Engine membership
$workspace.Members.Editor.Git = 'fixture/team/Editor'
$editor = $workspace.Members.Editor
$workspace.Members.Remove('Editor')
Assert-Route /first/Engine fixture/team/Engine membership
$workspace.Members.Editor = $editor
$workspace.Active = $false
Assert-Route /first/Engine fixture/team/Engine policy
$workspace.Active = $true
$workspace.Allowed = $false
Assert-Route /first/Engine fixture/team/Engine policy
$workspace.Allowed = $true
$files[$first].Enabled = $false
Assert-Route /first/Engine fixture/team/Engine policy
$files[$first].Enabled = $true
$registry += $workspace
Assert-Route /first/Engine fixture/team/Engine registration
$registry = @($workspace, $solo)
$original = $workspace.Installation
$workspace.Installation = $solo.Installation
Assert-Route /first/Engine fixture/team/Engine mapping
$workspace.Installation = [guid]::Empty
Assert-Route /first/Engine fixture/team/Engine mapping
$workspace.Installation = $original

# A move preserves the verified identity. A stale mapping must fail first.
$moved = '/moved/.governance/mcp/bridge.sqlite'
$workspace.Root = '/moved'
foreach ($name in $names) { $workspace.Members[$name].Path = "/moved/$name" }
$files[$moved] = $files[$first]
$files.Remove($first)
Assert-Route /moved/Editor fixture/team/Editor mapping
$mapping[$workspace.Installation].Root = $workspace.Root
Assert-Route /first/Engine fixture/team/Engine registration
Assert-Route /moved/Engine fixture/team/Engine $moved

# Leave valid-looking decoys. A missing store cannot fall back to a member or runtime.
$files['/moved/Engine/.governance/mcp/bridge.sqlite'] = $files[$moved]
$files['/runtime/mcp/bridge.sqlite'] = $files[$moved]
$files.Remove($moved)
Assert-Route /moved/Engine fixture/team/Engine unavailable
Assert-Route /solo/Engine fixture/independent/Engine $other
$files[$moved] = New-TestStore $workspace @('Engine')
Assert-Route /moved/Engine fixture/team/Engine $moved
$files[$moved].Id = 'independent'
Assert-Route /moved/Engine fixture/team/Engine identity
$files[$moved].Id = 'team'
$files[$moved].Kind = 'project'
Assert-Route /moved/Engine fixture/team/Engine identity
$files[$moved].Kind = 'workspace'
$files[$moved].Schema = 2
Assert-Route /moved/Engine fixture/team/Engine identity
$files[$moved].Schema = 1

# Reuse the original path, activation ID and Git bindings after deactivation.
$registry = @($solo)
$mapping.Remove($workspace.Installation)
$fresh = New-TestOwner workspace team '/first' $names
$registry += $fresh
$mapping[$fresh.Installation] = @{ Root = $fresh.Root; Schema = 1 }
$files[$first] = $files[$moved]
Assert-Route /first/Engine fixture/team/Engine identity
$files[$first] = New-TestStore $fresh $names
Assert-Route /first/Engine fixture/team/Engine $first
Write-Output "Synthetic Bridge routing passed: $checks cases."
