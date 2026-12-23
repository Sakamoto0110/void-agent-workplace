# Task-scoped release of explicitly registered build and publish intermediates.
function Assert-OutputPath([string]$Path) {
    for ($part = $Path; $part; $part = [IO.Path]::GetDirectoryName($part)) {
        try { $attributes = [IO.File]::GetAttributes($part) }
        catch [IO.FileNotFoundException] { continue }
        catch [IO.DirectoryNotFoundException] { continue }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked output path: '$part'." }
        $final = Get-FinalPath $part
        if (!$final -or !(ConvertTo-PlanPath $final).Equals((ConvertTo-PlanPath $part), $script:Ignore)) {
            throw "Output path cannot be resolved unambiguously: '$part'."
        }
    }
}

function Assert-PackageDestination($Path, $Policy, $Paths) {
    Assert-OutputPath $Path
    if ($Path -match '[\\/]\.local([\\/]|$)') { throw 'Keep the final package outside disposable .local storage.' }
    if (Test-RefusedTarget $Path @()) { throw "Invalid package destination: '$Path'." }
    $disposable = @($Policy.WorkRoots) + @($Policy.Adopted | ForEach-Object path) + @($Paths.Data, $Paths.Store)
    foreach ($root in $disposable) {
        if ((Test-Within $Path $root) -or (Test-Within $root $Path)) {
            throw 'Keep the final package outside disposable roots and VAW storage.'
        }
    }
}

function Get-VoidAgentPackageProof {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $ErrorActionPreference = 'Stop'
    $path = ConvertTo-PlanPath $Path
    Assert-OutputPath $path
    if (Test-RefusedTarget $path @()) { throw "Invalid package path: '$path'." }
    $item = Get-Item -LiteralPath $path -Force
    if (!$item.PSIsContainer) {
        if (!$item.Length) { throw 'The final package is empty.' }
        return [pscustomobject]@{path=$path;kind='file';sha256=(Get-VoidAgentFileHash $path);files=1;bytes=$item.Length}
    }
    # Match an entire versioned publish directory, including empty subdirectories.
    # Sort ordinally and hash NUL-delimited type, relative name and file digest.
    $entries = [Collections.Generic.SortedDictionary[string,string]]::new([StringComparer]::Ordinal)
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($path)
    $files = 0
    $bytes = 0L
    while ($pending.Count) {
        foreach ($child in (Get-ChildItem -LiteralPath $pending.Pop() -Force)) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked package entry: '$($child.FullName)'." }
            $relative = [IO.Path]::GetRelativePath($path,$child.FullName).Replace('\','/')
            if ($child.PSIsContainer) {
                $entries.Add($relative,'D')
                $pending.Push($child.FullName)
            } else {
                $entries.Add($relative,'F' + (Get-VoidAgentFileHash $child.FullName))
                $files++
                $bytes += $child.Length
            }
        }
    }
    if (!$files -or !$bytes) { throw 'The final package directory is empty.' }
    $hash = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        foreach ($entry in $entries.GetEnumerator()) {
            $hash.AppendData([Text.Encoding]::UTF8.GetBytes($entry.Key + [char]0 + $entry.Value + [char]0))
        }
        return [pscustomobject]@{path=$path;kind='directory';files=$files;bytes=$bytes;sha256=[Convert]::ToHexString($hash.GetHashAndReset()).ToLowerInvariant()}
    } finally { $hash.Dispose() }
}

# This is the single preflight for plan, explicit preview, and both sides
# of the claim. Never take a lock, create a directory or write proof here.
function Get-OutputDecision {
    param($Paths,$Policy,[string]$Path,[string]$OutputId,[string]$Outcome,[string]$ExpectedSha256,
        [string]$By,[string]$Task,[string]$EvidencePath,$InspectedItem)
    $plan = $null -ne $InspectedItem
    $parent = [IO.Path]::GetDirectoryName($Path)
    $project = $Policy.Projects | Where-Object { $_.workRoots -contains $parent }
    if (!$project -or !$project.releaseBuildOutputs) { throw 'This path is outside a project work root selected for build output release.' }
    if (Find-ItemHold $Path $Policy.Holds) {
        return [pscustomobject]@{eligible=$false;authorized=$false;absent=$false;legacy=(!$project.scopedPolicy -and $Policy.Mode -ceq 'delete');reasons=@('held')
            package=$null;evidence=$null;item=$null}
    }
    Assert-OutputPath $Path
    $receiptPath = Join-Path $Paths.Data "cleanup/receipts/output-$OutputId.json"
    Assert-OutputPath $receiptPath
    $prior = if ([IO.File]::Exists($receiptPath)) { (Read-VoidAgentJsonFile $receiptPath).Value }
    if ($prior -and ($prior.outputId -cne $OutputId -or $prior.path -ine $Path -or
        $prior.action -cne 'finish-output' -or $prior.contractId -cne $script:ContractId2)) { throw 'Output receipt mismatch.' }
    $decision = [ordered]@{eligible=$false; authorized=$false; legacy=$false; absent=$false; reasons=@()
        project=$project; record=$null; prior=$prior; package=$null; evidence=$null; receipt=$receiptPath; item=$null}
    if (![IO.Directory]::Exists($Path)) {
        if (!$prior -or (Test-Path -LiteralPath $Path)) { throw 'The registered output directory is missing or replaced.' }
        $decision.absent = $true
        $decision.package = $prior.package
        $decision.reasons = @('already_absent')
        return [pscustomobject]$decision
    }
    $identity = [VoidAgent.CleanupSweepNative]::Identity($Path)
    $recordFile = Read-CoordinationFile (Join-Path $Path $script:RecordName)
    $claim = Read-CoordinationFile (Join-Path $Path $script:ClaimName)
    if ($recordFile) {
        $record = $recordFile.Value
        if ((Get-RecordProblem $recordFile) -or $record.state -cne 'open' -or
            (Get-Prop $record 'outputId') -cne $OutputId -or (Get-Prop $record 'folderIdentity') -cne $identity -or
            (Get-Prop $record 'registeredPath') -ine $Path -or
            (Get-Prop $record 'outputKind') -cnotin @('build','publish')) { throw 'Output record or directory identity mismatch.' }
    } elseif ($prior -and $claim) {
        # Interruption between removal of the registration and removal of the claim.
        $record = $prior
    } else { throw 'The registered output record is missing.' }
    if (!$identity -or ($prior -and ($prior.folderIdentity -cne $identity -or (Get-Prop $prior 'result') -ceq 'removed'))) {
        throw 'Output directory identity mismatch since package verification.'
    }
    if ($prior) {
        foreach ($field in 'by','task','registeredProject','finalPath','outputKind','temporaryOnly','finishAuthority','category','ledgerInstallationId') {
            if ([string](Get-Prop $prior $field) -cne [string](Get-Prop $record $field)) { throw "Receipt mismatch for $field." }
        }
    }
    $decision.record = $record
    $authority = Get-Prop $record 'finishAuthority' $(if (Get-Prop $record 'artifactId') {'none'} else {'legacy'})
    $legacy = $authority -ceq 'legacy' -and !$project.scopedPolicy -and $Policy.Mode -ceq 'delete'
    $scoped = $authority -ceq 'root' -and $parent -in $project.finishOutputRoots -and
        (Get-Prop $record 'registeredProject') -ieq $project.root
    $decision.legacy = $legacy
    $decision.authorized = $legacy -or $scoped
    $reasons = [Collections.Generic.List[string]]::new()
    if (!$decision.authorized) { $reasons.Add('root_not_authorized') }
    if ($claim -and (!$prior -or !$claim.Value -or (Get-Prop $claim.Value 'path') -ine $Path -or
        (Get-Prop $claim.Value 'identity') -cne $identity -or (Get-Prop $claim.Value 'outputId') -cne $OutputId -or
        (Get-Prop $claim.Value 'contractId') -cne $script:ContractId2)) { $reasons.Add('claim_mismatch') }
    if ($authority -ceq 'root' -and ($record.by -cne $By -or $record.task -cne $Task)) { $reasons.Add('producer_confirmation_required') }
    if ([string](Get-Prop $record 'ledgerInstallationId') -cne $project.ledgerInstallationId) { $reasons.Add('ledger_mismatch') }
    if ($authority -ceq 'root' -or (Get-Prop $record 'category')) {
        $expected = if ($record.temporaryOnly) { 'Temporary' } else { 'Intermediate' }
        if ($record.category -cne $expected -or $record.artifactId -cne $OutputId) { $reasons.Add('classification_mismatch') }
    }
    if ($Outcome -cne 'succeeded') { $reasons.Add("producer_$Outcome") }
    if (Get-Prop $record 'retainedOutcome') { $reasons.Add('retained_for_review') }
    if ($plan -and !$claim) {
        $item = $InspectedItem
    } else {
        $context = New-SweepContext $Policy $Paths $Path
        $item = Get-SweepItem $context $Path work $project $parent $null -Recovery:([bool]$claim) -OutputId $OutputId
    }
    $decision.item = $item
    if ($item.identity -cne $identity) { $reasons.Add('identity_changed') }
    if ($plan -and $item.verdict -ceq 'in-use' -and 'record_open' -in $item.reasons) {
        foreach ($reason in $item.reasons) { if ($reason -cne 'record_open') { $reasons.Add($reason) } }
    } elseif ($item.verdict -cne 'expire') {
        $reasons.Add($item.verdict)
        foreach ($reason in $item.reasons) { $reasons.Add($reason) }
    }
    if ($Outcome -ceq 'succeeded' -and (!$Plan -or $decision.authorized)) {
        if ($record.finalPath) {
            if ($record.temporaryOnly) { throw 'Conflicting output intent.' }
            Assert-PackageDestination $record.finalPath $Policy $Paths
            $package = Get-VoidAgentPackageProof $record.finalPath
            $pinned = if ($prior) { $prior.package.sha256 } else { $ExpectedSha256 }
            if ($record.finalExisted -and !$pinned -and !$scoped -and !$Plan) { throw 'An existing destination needs ExpectedSha256 from this build or publish.' }
            if (!$pinned -and ($record.finalExisted -or $authority -ceq 'root')) { $reasons.Add('expected_digest_required') }
            if (($pinned -and $package.sha256 -ine $pinned) -or ($ExpectedSha256 -and $package.sha256 -ine $ExpectedSha256)) {
                throw 'The final package does not match the expected SHA-256.'
            }
            $decision.package = $package
        } elseif ($record.outputKind -cne 'build' -or $record.temporaryOnly -isnot [bool] -or !$record.temporaryOnly -or $ExpectedSha256) {
            throw 'A final package is required.'
        }
        if ($authority -ceq 'root') {
            $saved = Get-Prop $prior 'evidence'
            if (!$EvidencePath -and $saved) { $EvidencePath = $saved.path }
            if (!$EvidencePath) { $reasons.Add('saved_evidence_required') }
            else {
                $evidence = ConvertTo-PlanPath $EvidencePath
                Assert-PackageDestination $evidence $Policy $Paths
                if ($evidence -match '[\\/]\.local([\\/]|$)' -or ![IO.File]::Exists($evidence) -or
                    ($record.finalPath -and (Test-Within $evidence $record.finalPath))) {
                    throw 'Supply separate durable evidence outside disposable paths.'
                }
                $decision.evidence = Get-VoidAgentPackageProof $evidence
                if ($prior -and (!$saved -or $saved.path -ine $evidence -or $saved.sha256 -ine $decision.evidence.sha256)) {
                    throw 'Evidence does not match the verification receipt.'
                }
            }
        }
    }
    $decision.reasons = $reasons.ToArray()
    $decision.eligible = !$reasons.Count
    return [pscustomobject]$decision
}

function New-OutputProof($Check, $Policy, $Path) {
    $record = $Check.record
    $version = Read-VoidAgentVersion -Path (Join-Path $script:InfrastructureRoot 'version.json') -SchemaPath (Join-Path $script:InfrastructureRoot 'schemas/platform/version.schema.json')
    $proof = [ordered]@{schemaVersion=1;contractId=$script:ContractId2;action='finish-output'
        path=$Path;package=$Check.package;evidence=$Check.evidence;policyHash=$Policy.Hash
        platformVersion=$version.version;verifiedAt=[DateTimeOffset]::UtcNow.ToString('o');result='pending'}
    foreach ($key in 'outputId','folderIdentity','outputKind','task','by','finalPath','finalExisted','temporaryOnly',
        'registeredPath','registeredProject','purpose','category','finishAuthority','ledgerInstallationId','artifactId','campaign','fixtureKey','dependencies') {
        if ($record.PSObject.Properties.Name -contains $key) { $proof[$key] = $record.$key }
    }
    [pscustomobject]$proof
}

function Complete-VoidAgentBuildOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$OutputId,
        [Parameter(Mandatory)][ValidateSet('succeeded','failed','cancelled')][string]$Outcome,
        [ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedSha256,
        [string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot,
        [string]$By, [string]$Task, [string]$EvidencePath, [switch]$Preview, [switch]$Apply
    )
    $ErrorActionPreference = 'Stop'
    if (!$IsWindows) { throw 'Workspace cleanup is implemented for Windows only.' }
    if ($Apply -and $Preview) { throw 'Select Apply or Preview.' }
    $path = ConvertTo-PlanPath $Path
    $paths = Get-CleanupPaths $PolicyPath $StoreRoot $DataRoot
    $policy = Read-CleanupPolicy2 $paths.Policy $paths.Data $paths.Store
    $request = @{Paths=$paths;Policy=$policy;Path=$path;OutputId=$OutputId;Outcome=$Outcome
        ExpectedSha256=$ExpectedSha256;By=$By;Task=$Task;EvidencePath=$EvidencePath}
    $check = Get-OutputDecision @request
    if ($check.absent) {
        if ($Apply -and (Get-Prop $check.prior 'ledgerPending')) {
            $receipt = $check.prior
            if ($receipt.result -cne 'removed' -or !$receipt.completedAt -or $receipt.by -cne $By -or $receipt.task -cne $Task -or
                $receipt.registeredPath -ine $path -or $receipt.registeredProject -ine $check.project.root -or
                $receipt.artifactId -cne $OutputId -or !$receipt.ledgerInstallationId -or
                $receipt.ledgerInstallationId -cne $check.project.ledgerInstallationId) { throw 'Cannot replay a different ledger operation.' }
            Sync-RemovalLedger $check.project $receipt $check.receipt
        }
        return [pscustomobject]@{status='already_absent';path=$path;receipt=$check.receipt;package=$check.package}
    }
    if ('held' -in $check.reasons -and !$Preview -and ($Apply -or $check.legacy)) {
        return [pscustomobject]@{status='held';path=$path;reason='owner hold'}
    }
    if ($Preview -or (!$Apply -and !$check.legacy)) {
        return [pscustomobject]@{status='report_only';path=$path;eligible=$check.eligible;reasons=$check.reasons
            authorized=$check.authorized;package=$check.package;evidence=$check.evidence;item=$check.item}
    }
    if (!$check.authorized) { throw 'No matching finish-output authority at registration and completion.' }
    $control = Join-Path $paths.Data 'cleanup'
    $lockPath = Join-Path $control 'sweep.lock'
    Assert-OutputPath $lockPath
    [void][IO.Directory]::CreateDirectory($control)
    try { $lock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None') }
    catch [IO.IOException] { return [pscustomobject]@{status='locked';path=$path} }
    try {
        if ((Get-VoidAgentFileHash $paths.Policy) -ine $policy.Hash) { throw 'Policy changed. Retry under the current selection.' }
        $check = Get-OutputDecision @request
        if ($check.absent) { return [pscustomobject]@{status='already_absent';path=$path;receipt=$check.receipt;package=$check.package} }
        if (!$check.authorized) { throw 'Output authority changed.' }
        if ($Outcome -ne 'succeeded') {
            if ($check.prior -or $check.item.claim -or 'producer_confirmation_required' -in $check.reasons -or
                'ledger_mismatch' -in $check.reasons -or 'classification_mismatch' -in $check.reasons) {
                throw 'A verified operation or a different producer cannot change the outcome.'
            }
            $reviewAt = [DateTime]::UtcNow.AddDays(7).ToString('o')
            if (!$check.legacy) {
                $record = $check.record
                if (Get-Prop $record 'retainedOutcome') {
                    if ($record.retainedOutcome -cne $Outcome) { throw 'The original outcome must be preserved.' }
                    $reviewAt = (ConvertTo-UtcValue $record.reviewAt).ToString('o')
                } else {
                    $record | Add-Member -NotePropertyName retainedOutcome -NotePropertyValue $Outcome
                    $record | Add-Member -NotePropertyName reviewAt -NotePropertyValue $reviewAt
                    Write-VoidAgentJsonFile -Path (Join-Path $path $script:RecordName) -Value $record | Out-Null
                }
            }
            Write-ArtifactLedger $check.project $check.record retained @{outcome=$Outcome;retention='review_after_seven_days'}
            return [pscustomobject]@{status='retained';outcome=$Outcome;path=$path;reviewAt=$reviewAt}
        }
        # Legacy callers pin the verified package while waiting for existing readers.
        if (!$check.eligible -and (!$check.legacy -or 'declared_use' -notin $check.reasons -or 'claim_mismatch' -in $check.reasons)) {
            return [pscustomobject]@{status='held';path=$path;reason=($check.reasons -join ', ');reasons=$check.reasons}
        }
        $proof = $check.prior
        if (!$proof) {
            $proof = New-OutputProof $check $policy $path
            Write-VoidAgentJsonFile -Path $check.receipt -Value $proof | Out-Null
        }
        if (!$check.eligible) {
            return [pscustomobject]@{status='held';path=$path;reason=($check.reasons -join ', ');receipt=$check.receipt}
        }
        $resuming = $null -ne $check.item.claim
        $claimPath = Join-Path $path $script:ClaimName
        if (!$resuming) {
            Write-NewJsonFile $claimPath ([ordered]@{schemaVersion=1;contractId=$script:ContractId2;sweepId="output-$OutputId"
                policyHash=$policy.Hash;path=$path;identity=$proof.folderIdentity;createdAt=[DateTime]::UtcNow.ToString('o');outputId=$OutputId})
        }
        Write-ArtifactLedger $check.project $proof removing @{operationId=$OutputId;retention=$check.receipt;logicalBytes=$check.item.logicalBytes}
        $fresh = Get-OutputDecision @request
        if (!$fresh.eligible -or !$fresh.item.claim -or $fresh.item.identity -cne $proof.folderIdentity -or
            (Get-VoidAgentFileHash $paths.Policy) -ine $policy.Hash) {
            return [pscustomobject]@{status='held';path=$path;reason="Recheck failed: $($fresh.reasons -join ', ')";receipt=$check.receipt}
        }
        $keep = [pscustomobject]@{ Now=[DateTime]::UtcNow; KeepSpan=[TimeSpan]::FromDays($policy.Thresholds.keepDays) }
        $result = Complete-ItemRemoval $path $proof.folderIdentity $keep
        $removed = $result.outcome -eq 'removed'
        $proof | Add-Member -Force -NotePropertyName result -NotePropertyValue $(if ($removed) { 'removed' } else { 'removal_failed' })
        $proof | Add-Member -Force -NotePropertyName reason -NotePropertyValue $result.reason
        if ($removed) { $proof | Add-Member -NotePropertyName completedAt -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) }
        $event = if (!$removed) { 'failed' } elseif ($resuming) { 'recovered' } else { 'removed' }
        if ($check.project.ledgerInstallationId) {
            $proof | Add-Member -Force -NotePropertyName ledgerPending -NotePropertyValue $true
            $proof | Add-Member -Force -NotePropertyName ledgerEvent -NotePropertyValue $event
        }
        Write-VoidAgentJsonFile -Path $check.receipt -Value $proof | Out-Null
        if ($check.project.ledgerInstallationId) { Sync-RemovalLedger $check.project $proof $check.receipt }
        return [pscustomobject]@{status=$(if ($removed) {'released'} else {'held'});path=$path;reason=$result.reason
            retentionStatus=$proof.result;package=$check.package;receipt=$check.receipt;resumed=$resuming}
    } finally { $lock.Dispose() }
}
