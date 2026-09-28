Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
$contractsModule = Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1'
Import-Module $filesystemModule -Force
Import-Module $contractsModule -Force

function Invoke-VoidAgentCampaignGit {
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

function Test-VoidAgentCampaignPathPattern {
    param([string]$Path, [string]$Pattern)

    $wildcard = [Management.Automation.WildcardPattern]::new(
        $Pattern.Replace('\', '/'),
        [Management.Automation.WildcardOptions]::CultureInvariant)
    return $wildcard.IsMatch($Path.Replace('\', '/'))
}

function Get-VoidAgentCampaignChangedPaths {
    param([string]$RepositoryPath, [string]$BaselineCommit)

    $paths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($arguments in @(
        @('diff', '--name-only', $BaselineCommit, 'HEAD', '--'),
        @('diff', '--name-only', 'HEAD', '--'),
        @('ls-files', '--others', '--exclude-standard')
    )) {
        $result = Invoke-VoidAgentCampaignGit -RepositoryPath $RepositoryPath -Arguments $arguments
        foreach ($path in @($result.Output)) {
            if ($path) { [void]$paths.Add(([string]$path).Replace('\', '/')) }
        }
    }
    return @($paths | Sort-Object)
}

function Get-VoidAgentCampaignFingerprint {
    param(
        [string]$RepositoryPath,
        $Campaign,
        [string[]]$ChangedPaths,
        [string]$Phase
    )

    $entries = foreach ($path in @($ChangedPaths | Sort-Object)) {
        $fullPath = Join-Path $RepositoryPath $path
        [pscustomobject]@{
            path = $path
            sha256 = if (Test-Path -LiteralPath $fullPath -PathType Leaf) {
                Get-VoidAgentFileHash -Path $fullPath
            }
            else { $null }
        }
    }
    $identity = [ordered]@{
        campaignId = [string]$Campaign.campaignId
        baseline = [string]$Campaign.baseline.commit
        phase = $Phase
        includePaths = @($Campaign.scope.includePaths)
        excludePaths = @($Campaign.scope.excludePaths)
        files = @($entries)
    }
    $json = $identity | ConvertTo-Json -Depth 20 -Compress
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString(
            $sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($json))) -replace '-', '').ToLowerInvariant()
    }
    finally { $sha256.Dispose() }
}

function Read-VoidAgentCampaign {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\campaign.schema.json')
    )

    Assert-VoidAgentJsonDocument -Path $Path -SchemaPath $SchemaPath | Out-Null
    return (Read-VoidAgentJsonFile -Path $Path).Value
}

function Save-VoidAgentCampaignRecord {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]$Record,
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\campaign-state-record.schema.json')
    )

    throw 'Campaigns are frozen by owner decision; new campaign records are disabled.'

    Assert-VoidAgentJsonValue -Value $Record -SchemaPath $SchemaPath | Out-Null
    return Write-VoidAgentJsonFile -Path $Path -Value $Record -WhatIf:$WhatIfPreference
}

function Invoke-VoidAgentCampaign {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$CampaignPath,

        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [ValidateSet('pre-commit', 'post-commit')]
        [string]$Phase = 'pre-commit',

        [switch]$Execute,

        [object[]]$PriorRecords = @(),

        [string]$AgentId = 'void-agent',

        [string]$AdapterId = 'platform',

        [string]$ProjectIdentity,

        [string]$ProfileId,

        [string]$ProfileRevision
    )

    # Preserve the implementation for review, but stop before any campaign work.
    throw 'Campaigns are frozen by owner decision; planning and execution are disabled.'

    $campaign = Read-VoidAgentCampaign -Path $CampaignPath
    $rootResult = Invoke-VoidAgentCampaignGit -RepositoryPath $RepositoryPath `
        -Arguments @('rev-parse', '--show-toplevel')
    $root = [IO.Path]::GetFullPath([string]$rootResult.Output[0])
    $branchResult = Invoke-VoidAgentCampaignGit -RepositoryPath $root `
        -Arguments @('branch', '--show-current')
    $branch = [string]$branchResult.Output[0]
    if (-not $branch) { $branch = '(detached)' }
    if ($branch -cne [string]$campaign.baseline.branch) {
        throw "Campaign branch '$($campaign.baseline.branch)' does not match current branch '$branch'."
    }

    $baseline = [string]$campaign.baseline.commit
    $baselineCheck = Invoke-VoidAgentCampaignGit -RepositoryPath $root `
        -Arguments @('merge-base', '--is-ancestor', $baseline, 'HEAD') -AllowFailure
    if ($baselineCheck.ExitCode -ne 0) {
        throw "Campaign baseline '$baseline' is missing or is not an ancestor of HEAD."
    }

    $changedPaths = @(Get-VoidAgentCampaignChangedPaths -RepositoryPath $root -BaselineCommit $baseline)
    $preExisting = @($campaign.baseline.preExistingPaths)
    $activeChanges = @($changedPaths | Where-Object { $_ -cnotin $preExisting })
    $scopeViolations = @($activeChanges | Where-Object {
        $candidate = $_
        $included = @($campaign.scope.includePaths | Where-Object {
            Test-VoidAgentCampaignPathPattern -Path $candidate -Pattern ([string]$_)
        }).Count -gt 0
        $excluded = @($campaign.scope.excludePaths | Where-Object {
            Test-VoidAgentCampaignPathPattern -Path $candidate -Pattern ([string]$_)
        }).Count -gt 0
        -not $included -or $excluded
    })
    $fingerprint = Get-VoidAgentCampaignFingerprint -RepositoryPath $root `
        -Campaign $campaign -ChangedPaths $activeChanges -Phase $Phase

    $finalizerResults = @()
    foreach ($finalizer in @($campaign.finalizers | Where-Object { [string]$_.phase -ceq $Phase })) {
        $selected = @($activeChanges | Where-Object {
            $candidate = $_
            @($finalizer.whenChanged | Where-Object {
                Test-VoidAgentCampaignPathPattern -Path $candidate -Pattern ([string]$_)
            }).Count -gt 0
        }).Count -gt 0
        if (-not $selected) {
            $finalizerResults += [pscustomobject]@{
                id = [string]$finalizer.id; phase = $Phase; status = 'not-applicable'; exitCode = $null
            }
            continue
        }

        $reused = @($PriorRecords | Where-Object {
            [string]$_.recordType -ceq 'campaign-state' -and
            [string]$_.payload.campaignId -ceq [string]$campaign.campaignId -and
            [string]$_.payload.fingerprint -ceq $fingerprint
        } | ForEach-Object { @($_.payload.finalizers) } | Where-Object {
            [string]$_.id -ceq [string]$finalizer.id -and
            [string]$_.phase -ceq $Phase -and
            [string]$_.status -ceq 'passed'
        }).Count -gt 0
        if ($reused) {
            $finalizerResults += [pscustomobject]@{
                id = [string]$finalizer.id; phase = $Phase; status = 'reused'; exitCode = 0
            }
            continue
        }

        if (-not $Execute) {
            $finalizerResults += [pscustomobject]@{
                id = [string]$finalizer.id; phase = $Phase; status = 'selected'; exitCode = $null
            }
            continue
        }
        if ($scopeViolations.Count -gt 0) {
            throw "Campaign scope violations prevent execution: $($scopeViolations -join ', ')"
        }

        $workingDirectory = Resolve-VoidAgentContainedPath -Root $root `
            -RelativePath ([string]$finalizer.workingDirectory) -AllowDot
        if (-not (Test-Path -LiteralPath $workingDirectory -PathType Container)) {
            throw "Finalizer '$($finalizer.id)' working directory does not exist."
        }

        $executable = [string]$finalizer.executable
        if ($executable.Contains('/') -or $executable.Contains('\')) {
            $resolvedExecutable = Resolve-VoidAgentContainedPath -Root $root -RelativePath $executable
            if (-not (Test-Path -LiteralPath $resolvedExecutable -PathType Leaf)) {
                throw "Finalizer '$($finalizer.id)' executable does not exist."
            }
        }
        else {
            $commands = @(Get-Command $executable -CommandType Application,ExternalScript -ErrorAction SilentlyContinue)
            if ($commands.Count -eq 0) {
                throw "Finalizer '$($finalizer.id)' executable '$executable' was not found."
            }
            $resolvedExecutable = $commands[0].Source
        }

        $executableName = [IO.Path]::GetFileName($resolvedExecutable).ToLowerInvariant()
        $invocationArguments = @($finalizer.arguments)
        if ($executableName -in @('cmd', 'cmd.exe', 'bash', 'bash.exe', 'sh', 'sh.exe')) {
            throw "Finalizer '$($finalizer.id)' cannot execute a command shell."
        }
        if ($executableName -in @('powershell', 'powershell.exe', 'pwsh', 'pwsh.exe')) {
            $fileIndex = -1
            for ($index = 0; $index -lt $invocationArguments.Count; $index++) {
                if ([string]$invocationArguments[$index] -ieq '-File') {
                    $fileIndex = $index
                    break
                }
            }
            if ($fileIndex -lt 0 -or $fileIndex + 1 -ge $invocationArguments.Count) {
                throw "Finalizer '$($finalizer.id)' may use PowerShell only with -File and a repository-contained script."
            }
            $invocationArguments[$fileIndex + 1] = Resolve-VoidAgentContainedPath `
                -Root $root -RelativePath ([string]$invocationArguments[$fileIndex + 1])
        }

        Push-Location $workingDirectory
        try {
            $commandOutput = @(& $resolvedExecutable @invocationArguments)
            $exitCode = $LASTEXITCODE
            if ($null -eq $exitCode) { $exitCode = 0 }
        }
        finally { Pop-Location }
        $status = if (@($finalizer.expectedExitCodes) -contains [int]$exitCode) { 'passed' } else { 'failed' }
        $finalizerResults += [pscustomobject]@{
            id = [string]$finalizer.id
            phase = $Phase
            status = $status
            exitCode = [int]$exitCode
            output = @($commandOutput | ForEach-Object { [string]$_ })
        }
    }

    $requiredFailures = @($finalizerResults | Where-Object {
        $result = $_
        [string]$result.status -ceq 'failed' -and
        @($campaign.finalizers | Where-Object {
            [string]$_.id -ceq [string]$result.id -and [bool]$_.required
        }).Count -gt 0
    })
    $state = if (-not $Execute) { 'planned' }
        elseif ($requiredFailures.Count -gt 0) { 'paused' }
        else { 'completed' }
    $payload = [pscustomobject]@{
        campaignId = [string]$campaign.campaignId
        state = $state
        outcomeScope = 'campaign-finalizers-only'
        phase = $Phase
        branch = $branch
        baselineCommit = $baseline
        fingerprint = $fingerprint
        changedPaths = @($changedPaths)
        activeChanges = @($activeChanges)
        scopeViolations = @($scopeViolations)
        finalizers = @($finalizerResults)
    }
    $record = New-VoidAgentRecordEnvelope `
        -RecordType campaign-state `
        -RecordId ([string]$campaign.campaignId + '-' + $Phase) `
        -AgentId $AgentId `
        -AdapterId $AdapterId `
        -ProjectIdentity $ProjectIdentity `
        -ProfileId $ProfileId `
        -ProfileRevision $ProfileRevision `
        -Payload $payload
    return Assert-VoidAgentJsonValue -Value $record `
        -SchemaPath (Join-Path $PSScriptRoot '..\..\schemas\records\campaign-state-record.schema.json')
}

Export-ModuleMember -Function @(
    'Invoke-VoidAgentCampaign',
    'Read-VoidAgentCampaign',
    'Save-VoidAgentCampaignRecord'
)
