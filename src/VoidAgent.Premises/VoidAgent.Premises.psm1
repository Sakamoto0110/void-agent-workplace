Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
$contractsModule = Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1'
Import-Module $filesystemModule -Force
Import-Module $contractsModule -Force

function Invoke-VoidAgentPremiseGit {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [switch]$AllowFailure
    )

    $output = @(& git -C $RepositoryPath @Arguments 2>$null)
    $exitCode = $LASTEXITCODE
    if (-not $AllowFailure -and $exitCode -ne 0) {
        throw "Git command failed: git $($Arguments -join ' ')"
    }
    return [pscustomobject]@{ Output = $output; ExitCode = $exitCode }
}

function Test-VoidAgentPathPattern {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Pattern
    )

    $normalizedPath = $Path.Replace('\', '/')
    $normalizedPattern = $Pattern.Replace('\', '/')
    $wildcard = [Management.Automation.WildcardPattern]::new(
        $normalizedPattern,
        [Management.Automation.WildcardOptions]::CultureInvariant)
    return $wildcard.IsMatch($normalizedPath)
}

function Get-VoidAgentPremiseChangedPaths {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [Parameter(Mandatory = $true)]
        [string]$BaselineCommit
    )

    $paths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($arguments in @(
        @('diff', '--name-only', $BaselineCommit, 'HEAD', '--'),
        @('diff', '--name-only', 'HEAD', '--'),
        @('ls-files', '--others', '--exclude-standard')
    )) {
        $result = Invoke-VoidAgentPremiseGit -RepositoryPath $RepositoryPath -Arguments $arguments
        foreach ($path in @($result.Output)) {
            if ($path) { [void]$paths.Add(([string]$path).Replace('\', '/')) }
        }
    }
    return @($paths | Sort-Object)
}

function Read-VoidAgentPremise {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\premise.schema.json')
    )

    Assert-VoidAgentJsonDocument -Path $Path -SchemaPath $SchemaPath | Out-Null
    return (Read-VoidAgentJsonFile -Path $Path).Value
}

function Save-VoidAgentPremiseEvaluation {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]$Record,
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\premise-evaluation-record.schema.json')
    )

    Assert-VoidAgentJsonValue -Value $Record -SchemaPath $SchemaPath | Out-Null
    return Write-VoidAgentJsonFile -Path $Path -Value $Record -WhatIf:$WhatIfPreference
}

function Test-VoidAgentPremise {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $Premise,

        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [string]$AgentId = 'void-agent',

        [string]$AdapterId = 'platform',

        [string]$ProjectIdentity,

        [string]$ProfileId,

        [string]$ProfileRevision
    )

    $rootResult = Invoke-VoidAgentPremiseGit -RepositoryPath $RepositoryPath `
        -Arguments @('rev-parse', '--show-toplevel')
    $root = [IO.Path]::GetFullPath([string]$rootResult.Output[0])
    $baseline = [string]$Premise.basis.validatedAtCommit
    $commitCheck = Invoke-VoidAgentPremiseGit -RepositoryPath $root `
        -Arguments @('cat-file', '-e', "$baseline^{commit}") -AllowFailure
    $ancestorCheck = if ($commitCheck.ExitCode -eq 0) {
        Invoke-VoidAgentPremiseGit -RepositoryPath $root `
            -Arguments @('merge-base', '--is-ancestor', $baseline, 'HEAD') -AllowFailure
    }
    else { [pscustomobject]@{ ExitCode = 1 } }

    $changedPaths = if ($commitCheck.ExitCode -eq 0) {
        @(Get-VoidAgentPremiseChangedPaths -RepositoryPath $root -BaselineCommit $baseline)
    }
    else { @() }
    $freshnessMatches = @($changedPaths | Where-Object {
        $candidate = $_
        @($Premise.freshness.invalidateWhenChanged | Where-Object {
            Test-VoidAgentPathPattern -Path $candidate -Pattern ([string]$_)
        }).Count -gt 0
    })

    $qualifying = @($Premise.contradictions | Where-Object {
        [string]$_.classification -ceq 'qualifying'
    })
    $distinctIdentities = @($qualifying | ForEach-Object { [string]$_.identity } | Sort-Object -Unique)
    $critical = @($qualifying | Where-Object { [string]$_.severity -ceq 'critical' })
    $declaredStatus = [string]$Premise.status
    $effectiveStatus = $declaredStatus
    $reasons = New-Object 'System.Collections.Generic.List[string]'

    if ($declaredStatus -cin @('broken', 'retired', 'superseded')) {
        $reasons.Add("Declared terminal status '$declaredStatus' is preserved.")
    }
    elseif ($declaredStatus -ceq 'draft') {
        $reasons.Add('Draft premises are not eligible for reuse.')
    }
    elseif ($critical.Count -gt 0 -or
        $distinctIdentities.Count -ge [int]$Premise.invalidation.distinctFailureThreshold) {
        $effectiveStatus = 'broken'
        $reasons.Add('The contradiction threshold was reached.')
    }
    elseif ($qualifying.Count -gt 0) {
        $effectiveStatus = 'challenged'
        $reasons.Add('At least one qualifying contradiction is unresolved.')
    }
    elseif ($Premise.freshness.expiresAtUtc -and
        [DateTimeOffset]::UtcNow -ge [DateTimeOffset]::Parse([string]$Premise.freshness.expiresAtUtc)) {
        $effectiveStatus = 'expired'
        $reasons.Add('The declared freshness deadline has passed.')
    }
    elseif ($commitCheck.ExitCode -ne 0 -or $ancestorCheck.ExitCode -ne 0) {
        $effectiveStatus = 'stale'
        $reasons.Add('The validation baseline is missing or is no longer an ancestor of HEAD.')
    }
    elseif ($freshnessMatches.Count -gt 0) {
        $effectiveStatus = 'stale'
        $reasons.Add('Repository changes matched freshness invalidation paths.')
    }
    elseif ($declaredStatus -in @('challenged', 'stale', 'expired')) {
        $reasons.Add("Declared status '$declaredStatus' requires an explicit governed transition.")
    }
    else {
        $effectiveStatus = 'active'
        $reasons.Add('No contradiction, expiry, or relevant repository drift was detected.')
    }

    $eligible = $effectiveStatus -ceq 'active'
    $payload = [pscustomobject]@{
        premiseId = [string]$Premise.premiseId
        declaredStatus = $declaredStatus
        effectiveStatus = $effectiveStatus
        eligible = $eligible
        baselineCommit = $baseline
        changedPaths = @($changedPaths)
        freshnessMatches = @($freshnessMatches)
        qualifyingContradictionIds = @($qualifying | ForEach-Object { [string]$_.id })
        distinctContradictionIdentities = @($distinctIdentities)
        reasons = @($reasons.ToArray())
    }

    $record = New-VoidAgentRecordEnvelope `
        -RecordType premise-evaluation `
        -RecordId ([string]$Premise.premiseId + '-evaluation') `
        -AgentId $AgentId `
        -AdapterId $AdapterId `
        -ProjectIdentity $ProjectIdentity `
        -ProfileId $ProfileId `
        -ProfileRevision $ProfileRevision `
        -Payload $payload
    return Assert-VoidAgentJsonValue -Value $record `
        -SchemaPath (Join-Path $PSScriptRoot '..\..\schemas\records\premise-evaluation-record.schema.json')
}

Export-ModuleMember -Function @(
    'Read-VoidAgentPremise',
    'Save-VoidAgentPremiseEvaluation',
    'Test-VoidAgentPremise'
)
