param(
    [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'),
    [string]$CheckerScript = (Join-Path $PSScriptRoot '../scripts/checkdocs.ps1')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$checker = $CheckerScript
$base = [IO.Path]::GetTempPath()
$fixture = Join-Path $base ('scoped-docs-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($fixture) | Out-Null
$script:count = 0
function Save([string]$name, [string]$value) {
    $path = Join-Path $fixture $name
    [IO.Directory]::CreateDirectory((Split-Path $path)) | Out-Null
    [IO.File]::WriteAllText($path, $value)
}
function Json([string]$name, $value) { Save $name ($value | ConvertTo-Json -Depth 20) }
function Check([int]$expected, [string]$message, [string]$diagnostic = '') {
    $before = @((Get-ChildItem -LiteralPath $fixture -File -Recurse -Force | Sort-Object FullName | Get-FileHash).Hash)
    $output = & (Join-Path $PSHOME 'pwsh') -NoProfile -NonInteractive -File $checker -RepositoryPath (Join-Path $fixture 'a') -ConfigPath (Join-Path $fixture 'a/config.json') -IncludeUntracked 2>&1
    if ($LASTEXITCODE -ne $expected -or ($diagnostic -and ($output -join "`n") -notlike "*$diagnostic*")) { throw "$message : $output" }
    $after = @((Get-ChildItem -LiteralPath $fixture -File -Recurse -Force | Sort-Object FullName | Get-FileHash).Hash)
    if (($before -join ',') -cne ($after -join ',')) { throw "Checker wrote files: $message" }
    $script:count++
}
function Config([bool]$optional = $false, [string]$scopePath = '../b') {
    return @{ scopeId = 'alpha'; scopes = @(@{ id = 'beta'; path = $scopePath; optional = $optional }); identityManifest = 'registry.json' }
}
function Registry {
    return @{
        schemaVersion = 1
        identities = @(
            @{ key = 'alpha::SHARED'; scope = 'alpha'; path = 'README.md'; kind = 'document' },
            @{ key = 'beta::SHARED'; scope = 'beta'; path = 'Guide with spaces.md'; kind = 'document' },
            @{ key = 'beta::ENTRY'; scope = 'beta'; path = 'Guide with spaces.md'; anchor = 'details'; kind = 'item' }
        )
        aliases = @(@{ key = 'alpha::OLD'; scope = 'alpha'; path = 'old.md'; target = 'beta::SHARED' })
        projections = @(@{ scope = 'alpha'; path = 'catalog.md'; sources = @(@{ key = 'beta::SHARED'; sha256 = (Get-FileHash -LiteralPath (Join-Path $fixture 'b/Guide with spaces.md')).Hash.ToLowerInvariant() }) })
    }
}
function LocationRegistry {
    $reg = Registry
    $reg.locationAliases = @(@{ scope = 'alpha'; path = 'previous.md'; anchor = 'former-entry'; target = 'beta::ENTRY' })
    return $reg
}
try {
    Save 'a/README.md' "# Alpha`n**Document ID:** SHARED`n[Guide](<../b/Guide with spaces.md#details>)`n[Escaped](../b/Guide%20with%20spaces.md#details)`n[Reference][guide]`n[guide]: <../b/Guide with spaces.md#details>`n"
    Save 'a/old.md' '# Compatibility portal'
    Save 'a/catalog.md' '# Catalog'
    Save 'b/Guide with spaces.md' "# Beta`n**Document ID:** SHARED`n## Details`n"
    Save 'b/unrelated.md' '[Missing](not-present.md)'
    & git -C (Join-Path $fixture 'a') init --quiet
    Json 'a/config.json' (Config)
    Json 'a/registry.json' (Registry)
    foreach ($pair in @(@('a/config.json','checkdocs.schema.json'), @('a/registry.json','identity-registry.schema.json'))) {
        if (-not (Test-Json -Json (Get-Content -LiteralPath (Join-Path $fixture $pair[0]) -Raw) -SchemaFile (Join-Path $InfrastructureRoot "schemas/documentation/$($pair[1])"))) { throw "Fixture does not match schema: $($pair[0])" }
    }
    Check 0 'Cross-scope spaces, escaped paths, reference links, same local IDs and direct alias pass; unrelated peer files are not scanned'

    Save 'a/portal.md' "# Portal`n**Canonical:** Guide with spaces.md#details`n**Canonical scope:** beta`n"
    Check 0 'Portal Canonical path resolves from explicit scope root'
    Save 'a/portal.md' "# Portal`n**Canonical:** missing.md`n**Canonical scope:** beta`n"
    Check 1 'Scoped canonical file must exist' 'missing link'
    Save 'a/portal.md' "# Portal`n**Canonical:** Guide with spaces.md#wrong`n**Canonical scope:** beta`n"
    Check 1 'Scoped canonical anchor must exist' 'missing Canonical anchor'
    Save 'a/portal.md' "# Portal`n**Canonical:** ../a/README.md`n**Canonical scope:** beta`n"
    Check 1 'Canonical cannot leave its named scope even for another declared scope' 'Canonical path leaves'
    Save 'a/portal.md' "# Portal`n**Canonical:** README.md`n**Canonical scope:** unknown`n"
    Check 1 'Canonical scope must be explicitly declared' 'Canonical scope must identify'
    Save 'a/portal.md' "# Portal`n**Canonical:** missing.md`n"
    Check 0 'Absent Canonical scope retains legacy plain metadata behavior'
    Save 'a/portal.md' "# Portal`n**Canonical:** Guide with spaces.md#details`n**Canonical scope:** beta`n"

    $reg = Registry
    $reg.projections[0].sources = @()
    Json 'a/registry.json' $reg
    Check 1 'Empty projection sources are invalid' 'projection must have sources'
    $reg = Registry
    $reg.identities[0].scope = 'undeclared'
    Json 'a/registry.json' $reg
    Check 1 'Registry scope must be declared' 'undeclared identity scope'
    $reg = Registry
    $reg.identities[0].unexpected = 'bad'
    Json 'a/registry.json' $reg
    Check 1 'Registry shape rejects unknown identity fields' 'unknown field'
    Json 'a/registry.json' (Registry)

    Save 'a/extra.md' '[Escape](../../undeclared.md)'
    Check 1 'Undeclared traversal fails' 'leaves declared scopes'
    Save 'a/extra.md' '[Missing](../b/missing.md)'
    Check 1 'Missing peer target fails' 'missing link'
    Save 'a/extra.md' '[Anchor](<../b/Guide with spaces.md#wrong>)'
    Check 1 'Missing peer anchor fails' 'missing anchor'
    Save 'a/extra.md' '[Local](../b/.local/private.md)'
    Check 1 'Local state is forbidden in peer scopes' 'local state'
    Save 'a/extra.md' '# Additional'

    $originalReadme = Get-Content -LiteralPath (Join-Path $fixture 'a/README.md') -Raw
    Save 'a/README.md' ($originalReadme.Replace('../b/', '../absent/'))
    Json 'a/config.json' (Config $true '../absent')
    Check 0 'Absent optional peer permits bounded local checks with explicit limitations' 'portal.md: Canonical : optional scope beta unavailable'
    Json 'a/config.json' (Config $false '../absent')
    Check 1 'Absent required peer cannot qualify workspace' 'required scope unavailable'
    $cfg = Config $true '../absent'
    $cfg.identityManifest = '../absent/registry.json'
    Json 'a/config.json' $cfg
    Check 0 'Missing manifest in absent optional scope is explicitly unvalidated' 'identityManifest : optional scope beta unavailable'
    Save 'a/README.md' $originalReadme
    Json 'a/config.json' (Config $true)
    Save 'a/extra.md' '[Missing](../b/missing.md)'
    Check 1 'Available optional scope still requires valid targets' 'missing link'
    Save 'a/extra.md' '# Additional'
    Json 'a/config.json' (Config $false '.')
    Check 1 'Overlapping roots fail' 'overlapping'
    Json 'a/config.json' (Config)

    $reg = Registry
    $reg.identities += $reg.identities[0]
    Json 'a/registry.json' $reg
    Check 1 'Duplicate qualified identities fail' 'duplicate canonical key'
    $reg = Registry
    $reg.identities[0].key = 'alpha::WRONG'
    Json 'a/registry.json' $reg
    Check 1 'Canonical metadata must match suffix' 'Document ID differs'
    $reg = Registry
    $reg.aliases[0].key = 'alpha::SHARED'
    Json 'a/registry.json' $reg
    Check 1 'Alias and canonical keys are disjoint' 'alias key collision'
    $reg = Registry
    $reg.aliases += @{ key = 'alpha::CHAIN'; scope = 'alpha'; path = 'old.md'; target = 'alpha::OLD' }
    Json 'a/registry.json' $reg
    Check 1 'Alias chains fail' 'chains/cycles'
    $reg.aliases[0].target = 'alpha::CHAIN'
    Json 'a/registry.json' $reg
    Check 1 'Alias cycles fail' 'chains/cycles'
    $reg = Registry
    $reg.aliases[0].path = 'missing.md'
    Json 'a/registry.json' $reg
    Check 1 'Alias source must exist' 'missing link'
    $reg = Registry
    $reg.identities[2].anchor = 'wrong'
    Json 'a/registry.json' $reg
    Check 1 'Canonical item must have its anchor' 'missing identity anchor'
    $reg = Registry
    $reg.identities[2].path = '../a/README.md'
    Json 'a/registry.json' $reg
    Check 1 'Registry locations cannot escape their own scope' 'identity path leaves'
    $reg = Registry
    $reg.projections[0].sources[0].sha256 = '0' * 64
    Json 'a/registry.json' $reg
    Check 1 'Changed source bytes fail projection freshness' 'stale catalog projection'
    $reg = Registry
    $reg.projections[0].sources[0].key = 'alpha::OLD'
    Json 'a/registry.json' $reg
    Check 1 'Projection sources must be canonical' 'invalid canonical source'

    $cfg = Config
    $cfg.identityBaseline = 'baseline.json'
    Json 'a/config.json' $cfg
    Json 'a/baseline.json' (Registry)
    $reg = Registry
    $reg.identities = @($reg.identities | Where-Object { $_.key -cne 'beta::ENTRY' })
    Json 'a/registry.json' $reg
    Check 1 'Baseline rejects removed identities' 'baseline canonical identity removed'
    $reg = Registry
    $reg.identities[2].kind = 'document'
    Json 'a/registry.json' $reg
    Check 1 'Baseline rejects kind reassignment' 'baseline canonical identity removed or reassigned'
    $reg = Registry
    $reg.aliases[0].target = 'alpha::SHARED'
    Json 'a/registry.json' $reg
    Check 1 'Baseline rejects alias retargeting' 'baseline alias removed or reassigned'
    $reg = Registry
    Save 'a/relocated.md' '# Supplemental owner'
    $reg.identities[2].scope = 'alpha'
    $reg.identities[2].path = 'relocated.md'
    $reg.identities[2].anchor = 'supplemental-owner'
    Json 'a/registry.json' $reg
    Check 0 'Qualified identity survives explicit location relocation'

    Json 'a/config.json' (Config)
    Save 'a/previous.md' "# Previous owner`n## Former entry`n"
    Save 'a/retired.md' '# Retired document'
    $reg = LocationRegistry
    $reg.locationAliases += @{ scope = 'alpha'; path = 'retired.md'; target = 'beta::SHARED' }
    Json 'a/registry.json' $reg
    if (-not (Test-Json -Json (Get-Content -LiteralPath (Join-Path $fixture 'a/registry.json') -Raw) -SchemaFile (Join-Path $PSScriptRoot '../schemas/documentation/identity-registry.schema.json'))) { throw 'Location alias registry does not match schema.' }
    Check 0 'Location aliases support an anchored item and whole document without inventing new keys'
    $reg = LocationRegistry
    $reg.locationAliases[0].path = 'missing.md'
    Json 'a/registry.json' $reg
    Check 1 'Location alias source must exist' 'missing link'
    $reg = LocationRegistry
    $reg.locationAliases[0].anchor = 'missing-fragment'
    Json 'a/registry.json' $reg
    Check 1 'Location alias fragment must exist' 'missing identity anchor'
    $reg = LocationRegistry
    $reg.locationAliases[0].scope = 'unknown'
    Json 'a/registry.json' $reg
    Check 1 'Location alias scope must be declared' 'undeclared identity scope'
    $reg = LocationRegistry
    $reg.locationAliases[0].path = '../b/Guide with spaces.md'
    Json 'a/registry.json' $reg
    Check 1 'Location alias cannot leave its named scope' 'identity path leaves'
    $reg = LocationRegistry
    $reg.locationAliases[0].target = 'alpha::OLD'
    Json 'a/registry.json' $reg
    Check 1 'Location aliases cannot target identity aliases' 'location alias target must be a direct canonical key'
    $reg = LocationRegistry
    $reg.locationAliases[0].target = 'alpha::UNKNOWN'
    Json 'a/registry.json' $reg
    Check 1 'Location alias target must be registered' 'location alias target must be a direct canonical key'
    $reg = LocationRegistry
    $reg.locationAliases += @{ scope = 'alpha'; path = './previous.md'; anchor = 'former-entry'; target = 'alpha::SHARED' }
    Json 'a/registry.json' $reg
    Check 1 'Normalized source coordinates must be unique' 'duplicate location alias source coordinate'
    $reg = LocationRegistry
    $reg.locationAliases[0].scope = 'beta'
    $reg.locationAliases[0].path = 'Guide with spaces.md'
    $reg.locationAliases[0].anchor = 'details'
    Json 'a/registry.json' $reg
    Check 1 'Location alias cannot shadow its own canonical coordinate' 'shadows a canonical coordinate'
    $reg.locationAliases[0].Remove('anchor')
    Json 'a/registry.json' $reg
    Check 1 'Location alias cannot shadow another canonical coordinate to create a chain' 'shadows a canonical coordinate'
    $reg = LocationRegistry
    $reg.locationAliases[0].path = 'old.md'
    $reg.locationAliases[0].Remove('anchor')
    Json 'a/registry.json' $reg
    Check 1 'Location alias cannot overlap an existing identity alias source' 'overlaps an identity alias source coordinate'
    $reg = LocationRegistry
    $reg.locationAliases[0].key = 'alpha::EXTRA'
    Json 'a/registry.json' $reg
    Check 1 'Location alias has no identity key field' 'unknown field: key'
    $reg = LocationRegistry
    $reg.locationAliases = @{}
    Json 'a/registry.json' $reg
    Check 1 'Location alias field must be an array' 'locationAliases must be an array'

    $cfg = Config
    $cfg.scopes += @{ id = 'gamma'; path = '../missing-scope'; optional = $true }
    Json 'a/config.json' $cfg
    $reg = LocationRegistry
    $reg.locationAliases[0].scope = 'gamma'
    Json 'a/registry.json' $reg
    Check 0 'Absent optional location source is explicitly not validated' 'location alias gamma/previous.md : optional scope gamma unavailable'
    $cfg.scopes[1].optional = $false
    Json 'a/config.json' $cfg
    Check 1 'Absent required location source fails full qualification' 'required scope unavailable'

    $cfg = Config
    $cfg.identityBaseline = 'baseline.json'
    Json 'a/config.json' $cfg
    Json 'a/baseline.json' (Registry)
    Json 'a/registry.json' (LocationRegistry)
    Check 0 'Old baseline without locationAliases permits introducing compatibility locations'
    Json 'a/baseline.json' (LocationRegistry)
    Check 0 'Recorded location alias continuity passes'
    $reg = LocationRegistry
    $reg.locationAliases[0].target = 'alpha::SHARED'
    Json 'a/registry.json' $reg
    Check 1 'Baseline rejects retargeted location alias' 'baseline location alias removed or reassigned'
    Json 'a/registry.json' (Registry)
    Check 1 'Baseline rejects removed location alias' 'baseline location alias removed or reassigned'
    $reg = LocationRegistry
    $reg.identities[2].scope = 'alpha'
    $reg.identities[2].path = 'relocated.md'
    $reg.identities[2].anchor = 'supplemental-owner'
    Json 'a/registry.json' $reg
    Check 0 'Baseline location alias permits canonical target relocation with unchanged key'

    Json 'a/config.json' (Config)
    Json 'a/registry.json' (Registry)
    # Windows directory junctions require no elevated symbolic-link privilege.
    $link = Join-Path $fixture 'junction'
    $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    New-Item -ItemType $linkType -Path $link -Target (Join-Path $fixture 'b') | Out-Null
    Json 'a/config.json' (Config $false '../junction')
    Check 1 'Reparse scope roots fail' 'reparse path'
    Json 'a/config.json' (Config)
    $inner = Join-Path $fixture 'b/inner'
    New-Item -ItemType $linkType -Path $inner -Target (Join-Path $fixture 'a') | Out-Null
    Save 'a/extra.md' '[Junction](../b/inner/README.md)'
    Check 1 'Reparse target ancestors fail' 'reparse path'
    # Remove junction nodes explicitly before recursive fixture cleanup.
    Remove-Item -LiteralPath $inner -Force
    Remove-Item -LiteralPath $link -Force
    Save 'a/extra.md' '# Additional'
    Check 0 'Final valid fixture passes'
    Write-Output "PASS: $script:count scoped documentation assertions; each invocation verified read-only"
} finally {
    foreach ($node in @((Join-Path $fixture 'junction'), (Join-Path $fixture 'b/inner'))) {
        $item = Get-Item -LiteralPath $node -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { Remove-Item -LiteralPath $node -Force }
    }
    if ((Split-Path $fixture -Parent) -ne $base.TrimEnd('/','\') -or (Split-Path $fixture -Leaf) -notlike 'scoped-docs-*') { throw 'Unsafe fixture cleanup.' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
