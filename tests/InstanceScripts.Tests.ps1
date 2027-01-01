#Requires -Version 7.3
# Run tools/databases/Build.ps1 first.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$tools = [IO.Path]::GetFullPath("$PSScriptRoot/../tools/databases")
$base = [IO.Directory]::CreateTempSubdirectory('vaw-db-test-').FullName
$runtime = Join-Path $base 'runtime'
$params = @{RuntimeRoot=$runtime; InstallationId='global'}
function Denied([scriptblock]$Test) {
    try { & $Test } catch { return }
    throw 'Unexpected success.'
}
try {
    [void][IO.Directory]::CreateDirectory($runtime)
    [IO.File]::WriteAllText("$runtime/version.json",'{"productId":"void-agent-workplace","version":"0.17.0.0"}')
    [IO.File]::WriteAllText("$runtime/vaw.ps1",'')
    git -C $runtime init -q
    if ($LASTEXITCODE) { throw 'Git initialization failed.' }
    Denied { & "$tools/New-Instance.ps1" @params }
    if (Test-Path "$runtime/databases") { throw 'Created an unprotected instance.' }
    & "$tools/Protect-Instance.ps1" @params
    if ((& "$tools/New-Instance.ps1" @params).result -ne 'Created' -or
        (& "$tools/New-Instance.ps1" @params).result -ne 'Already exists') { throw 'Unexpected creation result.' }
    # A candidate reader may inspect package metadata only. Both online
    # indexing and offline management must refuse before touching the store.
    $selection = Join-Path $runtime 'installations/installation.json'
    $owner = Join-Path $base 'pinned'
    $state = [IO.Directory]::CreateDirectory("$owner/.governance/state")
    $locator = Join-Path $state.FullName 'activation.json'
    [IO.File]::WriteAllText($locator, (@{platformVersion='0.17.0.0'; infrastructureRoot=$runtime; workplacePath=$owner} | ConvertTo-Json))
    [IO.File]::WriteAllText($selection, (@{schemaVersion=1; activationPath=$locator} | ConvertTo-Json))
    $original = [IO.File]::ReadAllBytes("$runtime/version.json")
    $before = (Get-ChildItem "$runtime/databases" -File -Recurse | Sort-Object FullName | Get-FileHash).Hash -join ','
    try {
        [IO.File]::WriteAllText("$runtime/version.json",'{"productId":"void-agent-workplace","version":"1.0.0.0"}')
        foreach ($command in 'Protect-Instance','Update-Instance','Update-DocumentIndex') {
            $options = $params.Clone()
            if ($command -eq 'Update-DocumentIndex') { $options.Review = $base }
            try { & "$tools/$command.ps1" @options; throw "Unexpected acceptance by $command." }
            catch { if ($_.Exception.Message -notmatch 'inspection only') { throw } }
        }
        if ((Test-Path "$runtime/installations/bridge.pause") -or
            ((Get-ChildItem "$runtime/databases" -File -Recurse | Sort-Object FullName | Get-FileHash).Hash -join ',') -cne $before) {
            throw 'Inspection changed the selected store or left a pause.'
        }
    } finally {
        [IO.File]::WriteAllBytes("$runtime/version.json",$original)
        [IO.File]::Delete($selection)
    }
    'PASS cross-generation instance protection and online/offline writer refusal'
    $reader = [IO.File]::Open("$runtime/mcp/bridge.lock",'Open','Read','Read')
    try {
        Denied { & "$tools/Update-Instance.ps1" @params }
        if (Test-Path "$runtime/installations/bridge.pause") { throw 'A busy writer was paused.' }
    } finally { $reader.Dispose() }
    $copy = Join-Path $base 'backup'
    $null = & "$tools/Backup-Instance.ps1" @params -Backup $copy
    $null = & "$tools/Update-Instance.ps1" @params
    $null = & "$tools/Repair-Instance.ps1" @params
    Denied { & "$tools/Reset-Instance.ps1" @params }
    $plan = & "$tools/Reset-Instance.ps1" @params -Preview
    $null = & "$tools/Reset-Instance.ps1" @params -Confirmation $plan.result.confirmation
    Denied { & "$tools/Restore-Instance.ps1" @params -Backup $copy }
    $plan = & "$tools/Restore-Instance.ps1" @params -Backup $copy -Preview
    $null = & "$tools/Restore-Instance.ps1" @params -Backup $copy -Confirmation $plan.result.confirmation
    $null = & "$tools/Test-Instance.ps1" @params
    Denied { & "$tools/Recover-Instance.ps1" @params }
    Denied { & "$tools/Remove-Instance.ps1" @params }
    $plan = & "$tools/Remove-Instance.ps1" @params -Preview
    $null = & "$tools/Remove-Instance.ps1" @params -Confirmation $plan.result.confirmation
    if ((Test-Path "$runtime/databases") -or (Test-Path "$runtime/installations/bridge.pause")) {
        throw 'Unexpected instance or pending pause.'
    }
    $null = & "$tools/Restore-Instance.ps1" @params -Backup $copy
    if ((git -C $runtime ls-files --others --exclude-standard -- databases '.vaw-data-*')) {
        throw 'Generated stores or journals visible to Git.'
    }
    'PASS private provisioning, cold reader protection, recovery and explicit destructive lifecycle'

    # Two independent owners, including a workspace with a member that has
    # no documentation namespace. Generate every registration inside this fixture.
    $team = Join-Path $base 'team'
    $member = Join-Path $team 'member'
    $solo = Join-Path $base 'solo'
    $catalog = @{schemaVersion=1; activations=@{}}
    foreach ($folder in $team,$member,$solo) {
        $id = [IO.Path]::GetFileName($folder)
        $kind = if ($folder -eq $team) { 'workspace' } else { 'project' }
        $gov = Join-Path $folder '.governance'
        [void][IO.Directory]::CreateDirectory("$gov/state")
        $identity = @{schemaVersion=1; id=$id; profileId=$id; infrastructureRoot=$runtime}
        $state = @{schemaVersion=1; id=$id; type=$kind; infrastructureRoot=$runtime}
        if ($kind -eq 'project') {
            $state.projectPath=$folder
            [IO.File]::WriteAllText("$gov/profile.json",($identity | ConvertTo-Json))
        } else { $state.workplacePath=$folder }
        $proof = @{id=$id; governanceId=[guid]::NewGuid().ToString('N')}
        $activation = "$gov/state/activation.json"
        [IO.File]::WriteAllText($activation, ($state | ConvertTo-Json))
        [IO.File]::WriteAllText("$gov/state/governance-origin.json", ($proof | ConvertTo-Json))
        $catalog.activations[$id] = @{governanceId=$proof.governanceId; type=$kind; activationPath=$activation}
    }
    $catalog.activations.member.workspaceId='team'
    [void][IO.Directory]::CreateDirectory("$runtime/registry")
    [IO.File]::WriteAllText("$runtime/registry/activations.json", ($catalog | ConvertTo-Json -Depth 6))
    $params.InstallationId = 'team'
    $null = & "$tools/New-Instance.ps1" @params
    $event = [ordered]@{artifactId=[guid]::NewGuid().ToString('N'); event='registered'
        path=(Join-Path $member 'generated/item'); category='Intermediate'; folderIdentity='fixture'
        by='producer'; task='compile'; purpose='test'; operationId='run'; dependencies=@('sample')}
    $persist = Join-Path $tools 'Write-ArtifactEvent.ps1'
    $first = & $persist @params -ProjectRoot $member -ArtifactEvent $event
    $event = @{ } + $event
    $again = & $persist @params -ProjectRoot $member -ArtifactEvent $event
    if (!$first.result.inserted -or $again.result.inserted -or $first.result.eventId -cne $again.result.eventId -or
        (Test-Path "$member/.governance/databases")) { throw 'Unexpected local event replay or routing.' }
    Denied { & $persist @params -ProjectRoot $solo -ArtifactEvent $event }
    $params.InstallationId = 'global'
    Denied { & $persist @params -ProjectRoot $member -ArtifactEvent $event }
    $params.InstallationId = 'solo'
    Denied { & $persist @params -ProjectRoot $solo -ArtifactEvent $event }
    if (Test-Path "$solo/.governance/databases") { throw 'Artifact writer created an instance.' }
    'PASS local workspace artifact route, replay, missing owner, global and sibling isolation'
    & "$PSScriptRoot/fixtures/ArtifactLedger.ps1" -RuntimeRoot $runtime -Workspace $team -Member $member
} finally {
    $root = Get-Item -LiteralPath $base -Force
    if ($root.Parent.FullName -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        $root.Name -like 'vaw-db-test-*' -and !$root.LinkTarget) { [IO.Directory]::Delete($root.FullName,$true) }
}
