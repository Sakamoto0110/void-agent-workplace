# Version 2 retention is local to the declared project. Neither accounting nor
# a budget grants authority to remove an item.
function Get-ProjectBudget($Project, $Holds, $ReportItems, $Loose) {
    $bytes = 0L
    $partial = $false
    foreach ($root in $Project.workRoots) {
        if (Find-Hold $root $Holds) { $partial = $true; continue }
        # The report already visited each direct child. Admission runs its own
        # scan only if the owner selected a hard limit.
        if ($null -ne $ReportItems) {
            foreach ($item in $ReportItems) {
                if ($item.root -ine $root) { continue }
                $bytes += $item.logicalBytes
                if ($item.partial) { $partial = $true }
            }
            foreach ($file in $Loose) {
                if ([IO.Path]::GetDirectoryName($file.path) -ine $root) { continue }
                $bytes += $file.bytes
                if ($file.partial) { $partial = $true }
            }
            continue
        }
        Assert-OutputPath $root
        if (![IO.Directory]::Exists($root)) { continue }
        $excluded = [string[]]@($Holds | Where-Object { Test-Within $_ $root })
        if ($excluded.Count) { $partial = $true }
        $scan = [VoidAgent.CleanupSweepNative]::Scan($root, $excluded, $false)
        $bytes += $scan.Bytes
        if ($scan.Errors.Count -or $scan.ReparsePoints.Count -or $scan.GitEntries.Count) { $partial = $true }
    }
    $limit = $Project.budgetBytes
    $level = if (!$limit) { 'unlimited' }
        elseif ($bytes -ge $limit) { 'exceeded' }
        elseif ($partial) { 'unknown' }
        elseif ($bytes -ge 0.95 * $limit) { 'critical' }
        elseif ($bytes -ge 0.8 * $limit) { 'warning' }
        else { 'normal' }
    [pscustomobject]@{project=$Project.root;logicalBytes=$bytes;limitBytes=$limit;level=$level;partial=$partial
        blockNew=($Project.blockAtBudget -and $level -in 'exceeded','unknown')}
}

function Set-RetentionDetails($Context, $Items) {
    # Group only successful snapshots. A failed rebuild cannot supersede a working one.
    $latest = @{}
    foreach ($item in $Items) {
        if ($item.category -ceq 'Incremental' -and $item.fixtureKey -and $item.outcome -ceq 'succeeded') {
            $key = $item.project + '|' + $item.fixtureKey
            if (!$latest[$key] -or $item.closedAt -gt $latest[$key]) { $latest[$key] = $item.closedAt }
        }
    }
    foreach ($item in $Items) {
        if ($item.category -ceq 'Incremental' -and $item.verdict -in 'active','expire' -and
            (!$item.fixtureKey -or $latest[$item.project + '|' + $item.fixtureKey] -eq $item.closedAt)) {
            $item.verdict = 'guarded'
            $item.reasons.Add('current_fixture')
        }
        if ($item.outcome -in 'failed','cancelled' -and $item.closedAt -and !$item.reviewAt) {
            $item.reviewAt = (ConvertTo-UtcValue $item.closedAt).AddDays(7).ToString('o')
        }
        if ($item.verdict -eq 'kept') {
            $dates = @($item.keep | Where-Object { $_.active -and $_.until -ne 'permanent' } | ForEach-Object until | Sort-Object)
            if ($dates.Count -and (!$item.reviewAt -or $dates[0] -lt $item.reviewAt)) { $item.reviewAt = $dates[0] }
        }
        if ($item.verdict -notin 'active','expire' -or $item.claim) { $item.eligibleAt = $null }
        $item.retentionStatus = if ($item.claim) { 'pending' }
            elseif ($item.verdict -ceq 'expire') { 'eligible' }
            elseif ($item.verdict -ceq 'active') { 'retained' }
            else { 'protected' }
        $id = if ($item.outputId) { $item.outputId } elseif ($item.claim) { $item.claim.outputId }
        if ($id -cnotmatch '^[0-9a-f]{32}$') { continue }
        try {
            $file = Join-Path $Context.Paths.Data "cleanup/receipts/output-$id.json"
            Assert-OutputPath $file
            $receipt = Read-CoordinationFile $file
            if ($receipt -and (Get-Prop $receipt.Value 'folderIdentity') -ceq $item.identity -and
                (Get-Prop $receipt.Value 'path') -ieq $item.path -and (Get-Prop $receipt.Value 'outputId') -ceq $id) {
                if ((Get-Prop $receipt.Value 'result') -ceq 'pending') {
                    $item.retentionStatus = 'pending'
                    $item.eligibleAt = $null
                    $item.reasons.Add('verification_pending')
                } elseif ((Get-Prop $receipt.Value 'result') -ceq 'removal_failed') {
                    $item.retentionStatus = 'removal_failed'
                    $item.eligibleAt = $null
                    $item.reasons.Add([string](Get-Prop $receipt.Value 'reason' 'removal_failed'))
                }
            }
            if ($item.state -ceq 'open' -or $item.claim) {
                $check = Get-OutputDecision -Paths $Context.Paths -Policy $Context.Policy -Path $item.path -OutputId $id -Outcome succeeded -InspectedItem $item
                $item.finishReasons = @($check.reasons)
                $item.finishEligible = $check.eligible
                if ($item.finishReasons.Count -and !@($item.finishReasons | Where-Object {
                    $_ -notin 'producer_confirmation_required','expected_digest_required','saved_evidence_required'
                }).Count) { $item.finishEligible = $null }
            }
        } catch {
            $item.finishEligible = $false
            $item.finishReasons = @($_.Exception.Message)
        }
    }
}

function Write-ArtifactLedger {
    param($Project, $Record, [string]$Event, $Details = @{})
    if (!$Project.ledgerInstallationId) { return }
    $runtime = $script:InfrastructureRoot
    $scriptPath = Join-Path $runtime 'tools/databases/Write-ArtifactEvent.ps1'
    if (![IO.File]::Exists($scriptPath)) {
        if ($runtime -notmatch '[\\/]scripts[\\/]runtime[\\/]?$') { throw 'The local artifact ledger writer is unavailable.' }
        $binding = [IO.Path]::GetFullPath((Join-Path $runtime '../../runtime.json'))
        Assert-OutputPath $binding
        $runtime = (Read-VoidAgentJsonFile -Path $binding).Value.sourceRoot
        $scriptPath = Join-Path $runtime 'tools/databases/Write-ArtifactEvent.ps1'
    }
    Assert-OutputPath $scriptPath
    if (![IO.File]::Exists($scriptPath)) { throw 'The local artifact ledger writer is unavailable.' }
    $eventData = [ordered]@{
        event=$Event; artifactId=$Record.artifactId; folderIdentity=$Record.folderIdentity
        path=$Record.registeredPath; category=$Record.category; by=$Record.by; task=$Record.task
        purpose=$Record.purpose; campaign=$Record.campaign; dependencies=@($Record.dependencies)
        fixtureKey=$Record.fixtureKey
    }
    foreach ($name in $Details.Keys) { $eventData[$name] = $Details[$name] }
    & $scriptPath -InstallationId $Project.ledgerInstallationId -ProjectRoot $Project.root -ArtifactEvent $eventData -RuntimeRoot $runtime | Out-Null
}

function Sync-RemovalLedger($Project, $Proof, $Path) {
    # The local ledger deduplicates the canonical event. A crash after the
    # insert but before the acknowledgement can therefore be retried.
    try {
        if ($Proof.ledgerEvent -cnotin 'removed','recovered','failed') { throw 'Invalid retention event.' }
        Write-ArtifactLedger $Project $Proof $Proof.ledgerEvent @{operationId=$Proof.outputId;outcome=$Proof.result;reason=$Proof.reason}
        $Proof.ledgerPending = $false
        Write-VoidAgentJsonFile -Path $Path -Value $Proof | Out-Null
    } catch {
        throw "Filesystem result '$($Proof.result)' is recorded at '$Path'. Local ledger acknowledgement pending. $($_.Exception.Message)"
    }
}

function Get-ArtifactOwner($File, $Item, $PolicyPath, $StoreRoot, $DataRoot) {
    if (!$File -or !(Get-Prop $File.Value 'ledgerInstallationId')) { return }
    $paths = Get-CleanupPaths $PolicyPath $StoreRoot $DataRoot
    $policy = Read-CleanupPolicy2 $paths.Policy $paths.Data $paths.Store
    $project = $policy.Projects | Where-Object { $_.workRoots -contains [IO.Path]::GetDirectoryName($Item) }
    if (!$project -or $project.ledgerInstallationId -cne $File.Value.ledgerInstallationId -or
        $project.root -ine $File.Value.registeredProject -or
        $File.Value.registeredPath -ine $Item -or $File.Value.folderIdentity -cne [VoidAgent.CleanupSweepNative]::Identity($Item)) {
        throw 'The registered artifact no longer matches its ledger or directory.'
    }
    return $project
}

function Invoke-VoidAgentReceiptMaintenance {
    [CmdletBinding()]
    param([string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot, [switch]$Apply)
    $ErrorActionPreference = 'Stop'
    if (!$IsWindows) { throw 'Workspace cleanup is implemented for Windows only.' }
    $paths = Get-CleanupPaths $PolicyPath $StoreRoot $DataRoot
    $policy = Read-CleanupPolicy2 $paths.Policy $paths.Data $paths.Store
    $control = Join-Path $paths.Data 'cleanup'
    $directory = Join-Path $control 'receipts'
    Assert-OutputPath $directory
    $cutoff = [DateTime]::UtcNow.AddDays(-$policy.Thresholds.receiptDays)
    $lock = $null
    $entries = [Collections.Generic.List[object]]::new()
    try {
        if ([IO.Directory]::Exists($directory)) {
            if ($Apply) {
                $lockPath = Join-Path $control 'sweep.lock'
                Assert-OutputPath $lockPath
                try { $lock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None') }
                catch [IO.IOException] { return [pscustomobject]@{status='locked'} }
            }
            foreach ($file in [IO.Directory]::GetFiles($directory,'*.json')) {
                $name = [IO.Path]::GetFileNameWithoutExtension($file)
                $record = Read-CoordinationFile $file
                if (!$record -or !$record.Value -or $record.Written -ge $cutoff) { continue }
                $value = $record.Value
                if ((Get-Prop $value 'contractId') -cne $script:ContractId2) { continue }
                # Only new terminal output receipts carry both the result and completion time.
                # Never infer completion from age, missing content, or an old verification.
                if ($name -cmatch '^output-([0-9a-f]{32})$') {
                    if ((Get-Prop $value 'outputId') -cne $Matches[1] -or (Get-Prop $value 'action') -cne 'finish-output' -or
                        (Get-Prop $value 'result') -cne 'removed' -or !(Get-Prop $value 'folderIdentity') -or
                        !(Get-Prop $value 'path') -or !(Get-Prop $value 'verifiedAt')) { continue }
                    $completed = ConvertTo-UtcValue (Get-Prop $value 'completedAt')
                    $verified = ConvertTo-UtcValue (Get-Prop $value 'verifiedAt')
                    if ((Get-Prop $value 'schemaVersion') -ne 1 -or !$verified -or !$completed -or
                        $verified -gt $completed -or (Get-Prop $value 'ledgerPending')) { continue }
                    try {
                        $original = ConvertTo-AbsolutePolicyPath $value.path 'Receipt path'
                        Assert-OutputPath $original
                        if (Test-Path -LiteralPath $original) { continue }
                    } catch { continue }
                } elseif ($name -cmatch '^\d{8}T\d{6}Z-[a-f0-9]{8}$' -and (Get-Prop $value 'sweepId') -ceq $name -and
                    (Get-Prop $value 'mode') -ceq 'report' -and $value.PSObject.Properties.Name -contains 'outcomes') {
                    $completed = ConvertTo-UtcValue (Get-Prop $value 'finishedAt')
                } else { continue }
                if (!$completed -or $completed -ge $cutoff) { continue }
                if ($Apply) {
                    if ((Get-VoidAgentFileHash $paths.Policy) -ine $policy.Hash) { throw 'Policy changed during receipt pruning.' }
                    Assert-OutputPath $file
                    [IO.File]::Delete($file)
                }
                $entries.Add($name)
            }
        }
        [pscustomobject]@{status=$(if ($Apply) {'pruned'} else {'preview'});receipts=$entries.ToArray();cutoff=$cutoff.ToString('o')}
    } finally { if ($lock) { $lock.Dispose() } }
}
