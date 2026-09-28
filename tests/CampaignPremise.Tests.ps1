$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.Campaigns\VoidAgent.Campaigns.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.Premises\VoidAgent.Premises.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force

$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }

function Write-TestJson { param([string]$Path, $Value) $utf8 = New-Object Text.UTF8Encoding($false); [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 30) + [Environment]::NewLine, $utf8) }

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = Join-Path $tempRoot ('VoidAgentWorkplace-domain-tests-' + [Guid]::NewGuid().ToString('N'))
$resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
if (-not $resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($resolvedTestRoot)).StartsWith('VoidAgentWorkplace-domain-tests-', [StringComparison]::Ordinal)) {
    throw "Refusing to use unsafe test directory '$resolvedTestRoot'."
}
New-Item -ItemType Directory -Path $resolvedTestRoot | Out-Null

try {
    $repository = Join-Path $resolvedTestRoot 'repository'
    New-Item -ItemType Directory -Path (Join-Path $repository 'src') -Force | Out-Null
    & git -C $repository init --initial-branch=main | Out-Null
    & git -C $repository config user.email 'void-tests@example.test'
    & git -C $repository config user.name 'Void Tests'
    Set-Content -LiteralPath (Join-Path $repository 'src\input.txt') -Value 'baseline' -Encoding utf8NoBOM
    & git -C $repository add .
    & git -C $repository commit -m baseline | Out-Null
    $baseline = [string](& git -C $repository rev-parse HEAD)

    $premise = [pscustomobject]@{
        schemaVersion = 1
        premiseId = 'sample-premise'
        statement = 'The synthetic input matches its validated baseline.'
        status = 'active'
        authority = [pscustomobject]@{ kind = 'owner'; source = 'test'; references = @() }
        scope = [pscustomobject]@{ paths = @('src/**'); campaignIds = @(); permittedShortcut = 'Skip repeated input discovery.' }
        basis = [pscustomobject]@{ validatedAtCommit = $baseline; evidenceReferences = @('test:baseline') }
        freshness = [pscustomobject]@{ expiresAtUtc = $null; invalidateWhenChanged = @('src/**') }
        invalidation = [pscustomobject]@{ distinctFailureThreshold = 2 }
        contradictions = @()
        statusHistory = @([pscustomobject]@{ status = 'active'; atUtc = [DateTimeOffset]::UtcNow.ToString('o'); reason = 'Accepted for test.'; evidenceReferences = @('test:baseline') })
        supersedes = @()
    }
    $premisePath = Join-Path $resolvedTestRoot 'premise.json'
    Write-TestJson -Path $premisePath -Value $premise
    $readPremise = Read-VoidAgentPremise -Path $premisePath
    $activeEvaluation = Test-VoidAgentPremise -Premise $readPremise -RepositoryPath $repository
    Assert-Equal 'active' $activeEvaluation.payload.effectiveStatus 'Fresh premise status mismatch.'
    Assert-True $activeEvaluation.payload.eligible 'Fresh premise should be eligible.'

    Set-Content -LiteralPath (Join-Path $repository 'src\input.txt') -Value 'changed' -Encoding utf8NoBOM
    $staleEvaluation = Test-VoidAgentPremise -Premise $readPremise -RepositoryPath $repository
    Assert-Equal 'stale' $staleEvaluation.payload.effectiveStatus 'Relevant drift must stale a premise.'
    Assert-True (-not $staleEvaluation.payload.eligible) 'Stale premise must not be eligible.'

    $campaign = [pscustomobject]@{
        schemaVersion = 1
        campaignId = 'sample-campaign'
        authority = [pscustomobject]@{ kind = 'test'; source = 'test-owner'; references = @('test:authorization') }
        baseline = [pscustomobject]@{ branch = 'main'; commit = $baseline; treeState = 'clean'; preExistingPaths = @() }
        scope = [pscustomobject]@{ includePaths = @('src/**'); excludePaths = @() }
        stages = @(
            [pscustomobject]@{ id = 'inspect'; description = 'Inspect input.'; completionCriteria = @('Input inspected.') },
            [pscustomobject]@{ id = 'validate'; description = 'Validate input.'; completionCriteria = @('Git finalizer passed.') }
        )
        finalizers = @([pscustomobject]@{
            id = 'git-status'; phase = 'pre-commit'; executable = 'git'; arguments = @('status', '--short');
            workingDirectory = '.'; whenChanged = @('src/**'); required = $true; expectedExitCodes = @(0)
        })
    }
    $campaignPath = Join-Path $resolvedTestRoot 'campaign.json'
    Write-TestJson -Path $campaignPath -Value $campaign
    # Active campaign behavior is parked; these assertions verify the freeze only.
    Assert-Equal 'sample-campaign' (Read-VoidAgentCampaign -Path $campaignPath).campaignId 'Historical inspection must remain available.'
    $beforeStatus = (& git -C $repository status --porcelain) -join "`n"
    foreach ($phase in @('pre-commit', 'post-commit')) {
        foreach ($execute in @($false, $true)) {
            $blocked = $false
            try { Invoke-VoidAgentCampaign -CampaignPath $campaignPath -RepositoryPath $repository -Phase $phase -Execute:$execute | Out-Null }
            catch { $blocked = $_.Exception.Message -like 'Campaigns are frozen*' }
            Assert-True $blocked "Campaign phase '$phase', execute '$execute' must be frozen."
        }
    }
    $outputPath = Join-Path $resolvedTestRoot 'blocked-record.json'
    $saveBlocked = $false
    try { Save-VoidAgentCampaignRecord -Record @{} -Path $outputPath | Out-Null }
    catch { $saveBlocked = $_.Exception.Message -like 'Campaigns are frozen*' }
    Assert-True $saveBlocked 'New campaign record persistence must be frozen.'
    $cliOutput = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot '..\scripts\invoke-campaign.ps1') -CampaignPath $campaignPath -RepositoryPath $repository -Execute -OutputPath $outputPath 2>&1)
    Assert-True ($LASTEXITCODE -ne 0) 'Frozen campaign CLI must fail.'
    Assert-True (($cliOutput -join "`n") -like '*Campaigns are frozen*') 'CLI must explain the freeze.'
    Assert-True (-not (Test-Path -LiteralPath $outputPath)) 'Frozen campaign must not write a record.'
    Assert-Equal $beforeStatus ((& git -C $repository status --porcelain) -join "`n") 'Frozen invocation must not mutate the repository.'

    Write-Output "PASS: $script:assertions campaign and premise assertions"
}
finally {
    if (Test-Path -LiteralPath $resolvedTestRoot) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
