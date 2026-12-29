#Requires -Version 7.3
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../tools/databases/Resolve-Instance.ps1')

$base = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$leaf = 'vaw-route-' + [guid]::NewGuid().ToString('N')
$sandbox = [IO.Directory]::CreateDirectory((Join-Path $base $leaf)).FullName
$runtime = Join-Path $sandbox 'Runtime'
$workspace = Join-Path $sandbox 'Team'
$registry = Join-Path $runtime 'registry/activations.json'
$index = @{schemaVersion=1; activations=@{}}

function Write-RouteFixture($File,$Data) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($File))
    [IO.File]::WriteAllText($File, ($Data | ConvertTo-Json -Depth 8 -Compress))
}

function Add-RouteFixture($Folder,$Id,$Namespace,$Kind='project') {
    $origin = [guid]::NewGuid().ToString('N')
    $file = Join-Path $Folder '.governance/state/activation.json'
    $state = @{schemaVersion=1; id=$Id; type=$Kind; infrastructureRoot=$runtime}
    if ($Kind -eq 'workspace') {
        $state.workplacePath = $Folder
        $state.workplaceId = $Namespace
    } else {
        $state.projectPath = $Folder
        Write-RouteFixture (Join-Path $Folder '.governance/profile.json') @{
            schemaVersion=1; id=$Id; profileId=$Namespace; infrastructureRoot=$runtime
        }
    }
    Write-RouteFixture $file $state
    Write-RouteFixture (Join-Path $Folder '.governance/state/governance-origin.json') @{id=$Id; governanceId=$origin}
    $index.activations[$Id] = @{type=$Kind; activationPath=$file; governanceId=$origin}
}

function Assert-RouteRejected($Id,$Expected) {
    try { $null = Resolve-VawDatabasePlan -RuntimeRoot $runtime -InstallationId $Id }
    catch {
        if ($_.Exception.Message -match $Expected) { return }
        throw
    }
    throw "Unexpectedly accepted '$Id' for $Expected."
}

try {
    Write-RouteFixture (Join-Path $runtime 'version.json') @{productId='void-agent-workplace'}
    [IO.File]::WriteAllText((Join-Path $runtime 'vaw.ps1'), '')
    if ((Resolve-VawDatabasePlan $runtime).routes.Count) { throw 'A fresh runtime must have no registered routes.' }
    Add-RouteFixture (Join-Path $sandbox 'Solo') solo local-project
    Add-RouteFixture $workspace team shared workspace
    $profile = Join-Path $workspace '.governance/workplaces/shared'
    $edges = @()
    $members = @()
    foreach ($name in 'Engine','Editor','Library','Tools') {
        $key = $name.ToLowerInvariant()
        $project = Join-Path $workspace $name
        Add-RouteFixture $project "member-$key" $key
        $members += @{profileId=$key}
        $edges += @{id=$key; path="../retired/$name"}
        Write-RouteFixture (Join-Path $project 'scripts/checkdocs.workspace.json') @{
            scopeId=$key; scopes=@(@{id='shared'; path='../.governance'})
        }
    }
    Write-RouteFixture $registry $index
    Write-RouteFixture (Join-Path $profile 'workplace.json') @{id='shared'; members=$members}
    $checker = Join-Path $profile 'docs/governance/checkdocs.json'
    Write-RouteFixture $checker @{scopeId='shared'; scopes=$edges}
    $before = [IO.File]::ReadAllText($checker)
    $router = Resolve-VawDatabasePlan $runtime
    $team = Resolve-VawDatabasePlan $runtime team
    $solo = Resolve-VawDatabasePlan $runtime solo
    if ($router.definition.scopes.Count -or $router.routes.Count -ne 6 -or
        @($router.routes | Where-Object parentId -eq team).Count -ne 4 -or
        ($router.routes | ConvertTo-Json) -match 'root|path|repository') { throw 'Unexpected machine routes.' }
    if ($team.definition.scopes.Count -ne 5 -or $team.warnings.Count -ne 4 -or
        $team.directory -cne (Join-Path $workspace '.governance/databases') -or
        $team.definition.scopes[0].id -cne 'shared' -or $team.routes.Count -or $solo.definition.scopes.Count -or
        [IO.File]::ReadAllText($checker) -cne $before -or (Test-Path -LiteralPath $team.directory)) {
        throw 'Unexpected local route or side effect.'
    }
    Assert-RouteRejected member-library 'Use the database of workspace'
    $catalog = Join-Path $runtime 'mcp/bridge-scopes.json'
    $owner = @{kind='workspace'; scope='team'; root=$workspace; governanceId=$index.activations.team.governanceId
        installationId=[guid]::NewGuid().ToString('D')}
    Write-RouteFixture $catalog @{schemaVersion=2; installations=@($owner)}
    Assert-RouteRejected team 'Incomplete Bridge transition'
    [IO.File]::WriteAllText((Join-Path $runtime 'mcp/bridge-scoped.required'),[guid]::NewGuid().ToString('D'))
    if ((Resolve-VawDatabasePlan $runtime team).definition.bridgeId -cne $owner.installationId -or
        (Resolve-VawDatabasePlan $runtime).definition.Contains('bridgeId')) { throw 'Incorrect Bridge owner.' }
    $owner.kind='project'
    Write-RouteFixture $catalog @{schemaVersion=2; installations=@($owner)}
    Assert-RouteRejected team 'Bridge installation does not match'
    Write-RouteFixture $catalog @{schemaVersion=1; installations=@($owner)}
    if ((Resolve-VawDatabasePlan $runtime team).definition.Contains('bridgeId')) {
        throw 'A legacy Bridge must stay separate.'
    }
    # Unenrolled legacy installs may have folder names that are not legal
    # search IDs. They must not gain a partial candidate during maintenance.
    $other = Join-Path $sandbox 'Other'
    Add-RouteFixture $other other team-docs workspace
    Add-RouteFixture (Join-Path $other 'Member With Spaces') other-member old-profile
    Write-RouteFixture (Join-Path $other '.governance/workplaces/team-docs/workplace.json') @{
        id='team-docs'; members=@(@{profileId='old-profile'})
    }
    Write-RouteFixture $registry $index
    $legacy = Resolve-VawDatabasePlan $runtime other
    if ($legacy.definition.scopes.Count -or $legacy.definition.Contains('workspaceDocuments') -or
        $team.definition.Contains('workspaceDocuments')) { throw 'Invalid candidate roster for existing bindings.' }
    $edges[0].path = '../../Engine'
    Write-RouteFixture $checker @{scopeId='shared'; scopes=$edges}
    Assert-RouteRejected team 'Unexpected documentation route'
    $index.activations.solo.governanceId = $index.activations.team.governanceId
    Write-RouteFixture $registry $index
    Assert-RouteRejected global 'Ambiguous or unverified'
    $index.activations.solo.governanceId = [guid]::NewGuid().ToString('N')
    Write-RouteFixture $registry $index
    Assert-RouteRejected solo 'proof mismatch'
    Write-Output 'PASS machine routes, shared scopes, path rebasing, child isolation, duplicate and mismatched ownership.'
} finally {
    $actual = (Get-Item -LiteralPath $sandbox -Force)
    if ($actual.LinkType -or $actual.FullName -cne (Join-Path $base $leaf)) { throw 'Unexpected fixture path.' }
    Remove-Item -LiteralPath $actual.FullName -Force -Recurse
}
