param([string]$EvidenceRoot)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$infrastructureRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Import-Module (Join-Path $infrastructureRoot 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
Import-Module (Join-Path $infrastructureRoot 'src/VoidAgent.Binding/VoidAgent.Binding.psm1') -Force

if (-not $EvidenceRoot) {
    $EvidenceRoot = Join-Path $infrastructureRoot '.local/baseline-adapter-tests'
}
$runRoot = Join-Path ([IO.Path]::GetFullPath($EvidenceRoot)) ('run-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $runRoot -Force | Out-Null
$script:assertions = 0
$script:commands = [Collections.Generic.List[object]]::new()

function Assert-True {
    param([bool]$Condition, [string]$Message)
    $script:assertions++
    if (-not $Condition) { throw $Message }
}

function Write-FixtureJson {
    param([string]$Path, $Value)
    $Value | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $Path -Encoding utf8
}

function Invoke-FixtureCli {
    param([string]$Script, [string[]]$Arguments, [switch]$ExpectFailure)
    $captured = @(& pwsh -NoProfile -NonInteractive -File $Script @Arguments 2>&1)
    $code = $LASTEXITCODE
    $text = ($captured | ForEach-Object { "$_" }) -join [Environment]::NewLine
    $script:commands.Add([pscustomobject]@{ script = $Script; arguments = $Arguments; exitCode = $code; output = $text })
    if ($ExpectFailure) {
        Assert-True ($code -ne 0) "Expected a rejected command: $Script $($Arguments -join ' ')"
        return $text
    }
    Assert-True ($code -eq 0) "Command failed ($code): $text"
    return ($text | ConvertFrom-Json)
}

try {
    $profiles = Join-Path $runRoot 'profiles'
    New-Item -ItemType Directory -Path $profiles | Out-Null
    $profileRoot = Join-Path $profiles 'sample'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample') -Destination $profileRoot -Recurse
    $compositionPath = Join-Path $profileRoot 'composition.json'
    $composition = Get-Content -LiteralPath $compositionPath -Raw | ConvertFrom-Json
    $composition.capabilities += [pscustomobject]@{ id = 'baseline-management'; version = '1' }
    Write-FixtureJson $compositionPath $composition
    $profilePath = Join-Path $profileRoot 'profile.json'

    $packages = @{}
    foreach ($agent in @('codex', 'claude')) {
        $destination = Join-Path $runRoot "packages/$agent"
        $install = Install-VoidAgentProfileAdapter -ProfilePath $profilePath -Adapter $agent -DestinationRoot $destination
        Assert-True ($install.status -eq 'installed') "$agent package installation failed."
        $packages[$agent] = $destination
        $manifest = Get-Content -LiteralPath (Join-Path $destination 'void-package.json') -Raw | ConvertFrom-Json
        Assert-True (@($manifest.capabilities | Where-Object { $_.id -eq 'baseline-management' -and $_.version -eq '1' }).Count -eq 1) 'Installed capability must be exact and unique.'
        Assert-True ($manifest.skills -contains 'void-baseline') 'Native baseline skill was not materialized.'
        Assert-True ($manifest.skills -notcontains 'void-baseline-propagation') 'A baseline-only profile received the propagation skill.'
        Assert-True ($manifest.contracts -contains 'void.baseline/1') 'Baseline contract was not selected.'
        foreach ($relative in @('void-baseline/SKILL.md', 'project-binding/scripts/baseline.ps1',
            'project-binding/scripts/runtime/src/VoidAgent.Baseline/VoidAgent.Baseline.psm1',
            'project-binding/scripts/runtime/contracts/baseline/baseline-contract.md',
            'project-binding/scripts/runtime/schemas/baseline/workspace.schema.json')) {
            Assert-True (Test-Path -LiteralPath (Join-Path $destination $relative) -PathType Leaf) "Missing installed runtime input: $relative"
        }
        $sharedInputs = @('contracts/baseline/baseline-contract.md') + @(
            'policy', 'candidate', 'snapshot', 'workspace', 'observation', 'operation-result', 'state', 'locations' |
                ForEach-Object { "schemas/baseline/$_.schema.json" }) + @(
            'src/VoidAgent.Baseline/Propagation.ps1',
            'schemas/baseline/propagation-plan.schema.json',
            'schemas/baseline/propagation-receipt.schema.json',
            'schemas/baseline/output-layout.schema.json',
            'schemas/baseline/output-slot.schema.json')
        foreach ($relative in $sharedInputs) {
            $sourceHash = (Get-FileHash -LiteralPath (Join-Path $infrastructureRoot $relative) -Algorithm SHA256).Hash
            $installedHash = (Get-FileHash -LiteralPath (Join-Path $destination "project-binding/scripts/runtime/$relative") -Algorithm SHA256).Hash
            Assert-True ($sourceHash -eq $installedHash) "$agent changed a shared baseline contract or schema: $relative"
        }
    }

    $repo = Join-Path $runRoot 'workspace'
    $outputRoot = Join-Path $runRoot 'outputs'
    $sdkRoot = Join-Path $runRoot 'sdk'
    $otherSdkRoot = Join-Path $runRoot 'other-sdk'
    $policyRoot = Join-Path $runRoot 'policy'
    foreach ($path in @($repo, $outputRoot, $sdkRoot, $otherSdkRoot, $policyRoot)) {
        New-Item -ItemType Directory -Path $path | Out-Null
    }
    & git -C $repo init --initial-branch=main | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Fixture repository creation failed.' }
    & git -C $repo remote add origin 'https://example.test/acme/sample.git'
    if ($LASTEXITCODE -ne 0) { throw 'Fixture remote configuration failed.' }
    Set-Content -LiteralPath (Join-Path $repo 'PROJECT.md') -Value '# Synthetic SDK consumer' -Encoding utf8
    & git -C $repo add PROJECT.md
    if ($LASTEXITCODE -ne 0) { throw 'Fixture source staging failed.' }
    & git -C $repo -c user.name='VAW Test' -c user.email='vaw-tests@example.test' commit -m 'Create synthetic SDK consumer' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Fixture source commit failed.' }
    $bindings = Join-Path $runRoot 'bindings.json'
    Register-VoidAgentBinding -RepositoryPath $repo -RemoteName origin -ProfileId sample -ProfileRevision 1 -ProfilesPath $profiles -BindingsPath $bindings | Out-Null

    foreach ($agent in @('codex', 'claude')) {
        $catalog = Invoke-FixtureCli (Join-Path $packages[$agent] 'project-binding/vaw.ps1') @(
            'skills', 'show', 'void-baseline', '-RepositoryPath', $repo, '-BindingsPath', $bindings, '-Json')
        Assert-True ($catalog.skills[0].name -eq 'void-baseline') 'Installed skill discovery selected a different skill.'
        Assert-True ($catalog.skills[0].contracts[0].id -eq 'void.baseline/1') 'Installed discovery returned a different contract.'
        Assert-True ([IO.Path]::GetFullPath($catalog.skills[0].contracts[0].path).StartsWith(
            [IO.Path]::GetFullPath($packages[$agent]) + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) 'Installed discovery escaped its package.'
    }
    $sourceCatalog = Invoke-FixtureCli (Join-Path $infrastructureRoot 'vaw.ps1') @(
        'skills', 'list', '-Agent', 'codex', '-RepositoryPath', $repo, '-BindingsPath', $bindings, '-ProfilesPath', $profiles, '-Json')
    Assert-True ($sourceCatalog.skills.name -contains 'void-baseline') 'Existing source skills route lost baseline discovery.'

    Set-Content -LiteralPath (Join-Path $sdkRoot 'payload.txt') -Value 'synthetic SDK content one' -Encoding utf8
    Set-Content -LiteralPath (Join-Path $otherSdkRoot 'payload.txt') -Value 'synthetic SDK content two' -Encoding utf8
    $effectivePath = Join-Path $repo 'effective.json'
    $dimensions = @{ flavor = 'optimized'; machine = 'synthetic' }
    Write-FixtureJson $effectivePath @{ sdk = $sdkRoot; dimensions = $dimensions }

    $inspector = @'
param([string]$RequestPath, [string]$ResponsePath)
$ErrorActionPreference = 'Stop'
$request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json
$effectivePath = Join-Path $request.workspace.root 'effective.json'
$effective = Get-Content -LiteralPath $effectivePath -Raw | ConvertFrom-Json
@{ schemaVersion=1; status='passed'; summary='Observed the fixture configuration.';
   artifacts=@(@{id='sdk'; root=$effective.sdk}); dimensions=$effective.dimensions;
   evidence=@($effectivePath); inUseSnapshotId=$null } |
    ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResponsePath -Encoding utf8
'@
    $handler = @'
param([string]$RequestPath, [string]$ResponsePath)
$ErrorActionPreference = 'Stop'
$request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json
$effective = Get-Content -LiteralPath (Join-Path $request.workspace.root 'effective.json') -Raw | ConvertFrom-Json
$payload = Get-Content -LiteralPath (Join-Path $effective.sdk 'payload.txt') -Raw
$output = Join-Path $request.workspace.outputRoots[0] 'consumed.json'
@{ consumedPayload=$payload; sdk=$effective.sdk } | ConvertTo-Json |
    Set-Content -LiteralPath $output -Encoding utf8
@{ schemaVersion=1; status='passed'; summary='Consumed the configured SDK.';
   outputs=@($output); evidence=@($output) } |
    ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResponsePath -Encoding utf8
'@
    $inspectorPath = Join-Path $policyRoot 'inspect.ps1'
    $handlerPath = Join-Path $policyRoot 'consume.ps1'
    $argumentsSchema = Join-Path $policyRoot 'arguments.schema.json'
    Set-Content -LiteralPath $inspectorPath -Value $inspector -Encoding utf8
    Set-Content -LiteralPath $handlerPath -Value $handler -Encoding utf8
    Write-FixtureJson $argumentsSchema @{ type='object'; additionalProperties=$false; properties=@{} }
    $policyPath = Join-Path $policyRoot 'policy.json'
    Write-FixtureJson $policyPath @{
        schemaVersion=1; contractId='void.baseline/1'; scopeId='package-parity'; storeKey='store'; requiredEvidence=@('fixture');
        consumers=@(@{id='consumer'; required=$true; artifactIds=@('sdk'); sourceAnchor=$null;
            inspector=@{path='inspect.ps1'; sha256=(Get-FileHash $inspectorPath -Algorithm SHA256).Hash.ToLowerInvariant()};
            operations=@(@{id='consume'; kind='execute';
                handler=@{path='consume.ps1'; sha256=(Get-FileHash $handlerPath -Algorithm SHA256).Hash.ToLowerInvariant()};
                argumentsSchema=@{path='arguments.schema.json'; sha256=(Get-FileHash $argumentsSchema -Algorithm SHA256).Hash.ToLowerInvariant()}})})
    }
    $locationsPath = Join-Path $runRoot 'locations.json'
    Write-FixtureJson $locationsPath @{schemaVersion=1; locations=@{store=(Join-Path $runRoot 'store'); sdk=$sdkRoot}}
    $evidence = Join-Path $runRoot 'fixture-evidence.txt'
    Set-Content -LiteralPath $evidence -Value 'Synthetic packaging fixture; no product acceptance claimed.' -Encoding utf8
    $candidatePath = Join-Path $runRoot 'candidate.json'
    Write-FixtureJson $candidatePath @{
        schemaVersion=1; scopeId='package-parity'; description='Synthetic installed adapter parity';
        artifacts=@(@{id='sdk'; locationKey='sdk'; files=@(); dimensions=$dimensions; source=@{commit=$null; contentId=$null}});
        evidence=@(@{id='fixture'; path=$evidence})
    }
    $workspacePath = Join-Path $runRoot 'workspace.json'
    Write-FixtureJson $workspacePath @{
        schemaVersion=1; id='fixture-attempt'; consumerId='consumer'; root=$repo; purpose='current'; snapshotId=$null;
        dimensions=$dimensions; outputRoots=@($outputRoot); projectionPath='.vaw/baseline.json'
    }
    $approval = Join-Path $runRoot 'approval.txt'
    Set-Content -LiteralPath $approval -Value 'Trusted test host authorizes this synthetic activation only.' -Encoding utf8
    $codex = Join-Path $packages.codex 'project-binding/vaw.ps1'
    $claude = Join-Path $packages.claude 'project-binding/vaw.ps1'
    $common = @('-PolicyPath', $policyPath, '-LocationsPath', $locationsPath)
    $propagationRejected = Invoke-FixtureCli $codex (@('baseline', 'propagate', '-ExpectedGeneration', '0', '-PlanPath', $candidatePath, '-PlanSha256', ('0' * 64)) + $common) -ExpectFailure
    Assert-True ($propagationRejected -like '*baseline-propagation*') 'A baseline-only installed package did not reject propagation enrollment.'
    $invalidCandidatePath = Join-Path $runRoot 'invalid-candidate.json'
    $invalidCandidate = Get-Content -LiteralPath $candidatePath -Raw | ConvertFrom-Json -AsHashtable
    $invalidCandidate.unrecognizedBaseline = 'must reject'
    Write-FixtureJson $invalidCandidatePath $invalidCandidate
    $invalidRejected = Invoke-FixtureCli $claude (@('baseline', 'capture', '-CandidatePath', $invalidCandidatePath) + $common) -ExpectFailure
    Assert-True ($invalidRejected -like '*unrecognizedBaseline*') 'Installed candidate rejection did not identify the unknown field.'
    $captured = Invoke-FixtureCli $codex (@('baseline', 'capture', '-CandidatePath', $candidatePath) + $common)
    Assert-True ($captured.snapshotId -match '^[0-9a-f]{64}$') 'Capture did not return a content identity.'
    $snapshotId = $captured.snapshotId
    $null = Invoke-FixtureCli $claude (@('baseline', 'approve', '-SnapshotId', $snapshotId, '-ApprovalReference', $approval) + $common)
    $null = Invoke-FixtureCli $codex (@('baseline', 'activate', '-SnapshotId', $snapshotId, '-ExpectedGeneration', '0', '-Reason', 'Synthetic package test') + $common)
    $null = Invoke-FixtureCli $claude (@('baseline', 'register', '-WorkspacePath', $workspacePath) + $common)
    $null = Invoke-FixtureCli $codex (@('baseline', 'sync', '-WorkspaceId', 'fixture-attempt') + $common)
    $result = Invoke-FixtureCli $claude (@('baseline', 'invoke', '-WorkspaceId', 'fixture-attempt', '-Operation', 'consume') + $common)
    Assert-True ($result.status -eq 'passed') 'Installed cross-agent operation did not pass.'
    $consumed = Get-Content -LiteralPath (Join-Path $outputRoot 'consumed.json') -Raw | ConvertFrom-Json
    Assert-True ($consumed.consumedPayload -like '*content one*') 'The fixture did not consume the approved payload.'
    $status = Invoke-FixtureCli $codex (@('baseline', 'status') + $common)
    Assert-True ($status.status -eq 'active' -and $status.generation -eq 1) 'Baseline-only installed status lost its internal propagation dependency.'
    $null = Invoke-FixtureCli (Join-Path $infrastructureRoot 'vaw.ps1') (@('baseline', 'verify', '-SnapshotId', $snapshotId) + $common)

    $beforeOutput = (Get-FileHash -LiteralPath (Join-Path $outputRoot 'consumed.json') -Algorithm SHA256).Hash
    Write-FixtureJson $effectivePath @{ sdk=$otherSdkRoot; dimensions=$dimensions }
    $null = Invoke-FixtureCli $codex (@('baseline', 'invoke', '-WorkspaceId', 'fixture-attempt', '-Operation', 'consume') + $common) -ExpectFailure
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $outputRoot 'consumed.json') -Algorithm SHA256).Hash -eq $beforeOutput) 'Rejected SDK selection still dispatched the effect.'
    Write-FixtureJson $effectivePath @{ sdk=$sdkRoot; dimensions=$dimensions }
    $null = Invoke-FixtureCli $claude (@('baseline', 'invoke', '-WorkspaceId', 'fixture-attempt', '-Operation', 'undeclared') + $common) -ExpectFailure
    $null = Invoke-FixtureCli $codex (@('baseline', 'status', '-RepositoryPath', $repo) + $common) -ExpectFailure

    $legacyRoot = Join-Path $runRoot 'packages/legacy'
    Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample/profile.json') -Adapter codex -DestinationRoot $legacyRoot | Out-Null
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $legacyRoot 'void-baseline'))) 'A non-enrolled profile received the new native skill.'
    $legacyRejected = Invoke-FixtureCli (Join-Path $legacyRoot 'project-binding/vaw.ps1') (@('baseline', 'status') + $common) -ExpectFailure
    Assert-True ($legacyRejected -like '*baseline-management*') 'Legacy package rejection did not identify missing capability enrollment.'

    $probePath = Join-Path $runRoot 'probe-installed.ps1'
    @'
param([string]$RuntimeRoot)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $RuntimeRoot 'src/VoidAgent.Baseline/VoidAgent.Baseline.psm1') -Force -DisableNameChecking
@{ modules=@(Get-Module -All | Where-Object { $_.Name -like 'VoidAgent.*' } | Select-Object Name,Path) } | ConvertTo-Json -Depth 6
'@ | Set-Content -LiteralPath $probePath -Encoding utf8
    foreach ($agent in @('codex', 'claude')) {
        $runtime = [IO.Path]::GetFullPath((Join-Path $packages[$agent] 'project-binding/scripts/runtime'))
        $probe = Invoke-FixtureCli $probePath @('-RuntimeRoot', $runtime)
        Assert-True ($probe.modules.Name -contains 'VoidAgent.Baseline') 'Installed module was not imported.'
        foreach ($module in $probe.modules) {
            Assert-True ([IO.Path]::GetFullPath($module.Path).StartsWith($runtime + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) "Installed runtime imported source outside its package: $($module.Path)"
        }
    }

    Write-FixtureJson (Join-Path $runRoot 'RESULT.json') @{status='passed'; assertions=$script:assertions; scope='Synthetic source/installed baseline adapter parity and rejection'; limitations=@('No product SDK consumer or whole-session containment qualification.'); commands=$script:commands.ToArray()}
    "PASS: $script:assertions baseline adapter assertions; evidence: $runRoot"
}
catch {
    Write-FixtureJson (Join-Path $runRoot 'RESULT.json') @{status='failed'; assertions=$script:assertions; error=$_.Exception.ToString(); commands=$script:commands.ToArray()}
    throw
}
