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

function Complete-VoidAgentBuildOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$OutputId,
        [Parameter(Mandatory)][ValidateSet('succeeded','failed','cancelled')][string]$Outcome,
        [ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedSha256,
        [string]$PolicyPath, [string]$StoreRoot, [string]$DataRoot
    )
    $ErrorActionPreference = 'Stop'
    if (!$IsWindows) { throw 'Workspace cleanup is implemented for Windows only.' }
    $path = ConvertTo-PlanPath $Path
    $paths = Get-CleanupPaths $PolicyPath $StoreRoot $DataRoot
    $policy = Read-CleanupPolicy2 $paths.Policy $paths.Data $paths.Store
    $parent = [IO.Path]::GetDirectoryName($path)
    $project = $policy.Projects | Where-Object { $_.workRoots -contains $parent }
    if (!$project -or !$project.releaseBuildOutputs) { throw 'This path is outside a project work root selected for build output release.' }
    Assert-OutputPath $path
    $control = Join-Path $paths.Data 'cleanup'
    [void][IO.Directory]::CreateDirectory($control)
    try { $lock = [IO.File]::Open((Join-Path $control 'sweep.lock'),'OpenOrCreate','ReadWrite','None') }
    catch [IO.IOException] { return [pscustomobject]@{status='locked';path=$path} }
    try {
        $receiptPath = Join-Path $control "receipts/output-$OutputId.json"
        $prior = if ([IO.File]::Exists($receiptPath)) { (Read-VoidAgentJsonFile $receiptPath).Value }
        if ($prior -and ($prior.outputId -cne $OutputId -or $prior.path -ine $path)) { throw 'Output receipt mismatch.' }
        if (![IO.Directory]::Exists($path)) {
            if (!$prior -or (Test-Path -LiteralPath $path)) { throw 'The registered output directory is missing or replaced.' }
            return [pscustomobject]@{status='already_absent';path=$path;receipt=$receiptPath;package=$prior.package}
        }
        $identity = [VoidAgent.CleanupSweepNative]::Identity($path)
        $recordFile = Read-CoordinationFile (Join-Path $path $script:RecordName)
        if ($recordFile) {
            $record = $recordFile.Value
            if ((Get-RecordProblem $recordFile) -or $record.state -cne 'open' -or
                (Get-Prop $record 'outputId') -cne $OutputId -or (Get-Prop $record 'folderIdentity') -cne $identity -or
                (Get-Prop $record 'registeredPath') -ine $path -or
                (Get-Prop $record 'outputKind') -cnotin @('build','publish')) { throw 'Output record or directory identity mismatch.' }
        } elseif ($prior -and $prior.folderIdentity -ceq $identity -and (Test-Path -LiteralPath (Join-Path $path $script:ClaimName))) {
            # The final filesystem steps may have removed the item record before an interruption.
            $record = $prior
        } else { throw 'The registered output record is missing.' }
        if ($prior -and $prior.folderIdentity -cne $identity) { throw 'The directory was replaced since package verification.' }
        if ($Outcome -ne 'succeeded') { return [pscustomobject]@{status='retained';outcome=$Outcome;path=$path} }

        $package = $null
        if ($record.finalPath) {
            Assert-PackageDestination $record.finalPath $policy $paths
            $package = Get-VoidAgentPackageProof $record.finalPath
            $pinned = if ($prior) { $prior.package.sha256 } else { $ExpectedSha256 }
            if ($record.finalExisted -and !$pinned) { throw 'An existing destination needs ExpectedSha256 from this build or publish.' }
            if (($pinned -and $package.sha256 -ine $pinned) -or ($ExpectedSha256 -and $package.sha256 -ine $ExpectedSha256)) {
                throw 'The final package does not match the expected SHA-256.'
            }
        } elseif ($record.outputKind -cne 'build' -or !$record.temporaryOnly -or $ExpectedSha256) {
            throw 'A final package is required.'
        }
        if ($policy.Mode -cne 'delete') { return [pscustomobject]@{status='report_only';path=$path;package=$package} }
        $context = New-SweepContext $policy $paths $path
        if (!$prior) {
            $version = Read-VoidAgentVersion -Path (Join-Path $script:InfrastructureRoot 'version.json') `
                -SchemaPath (Join-Path $script:InfrastructureRoot 'schemas/platform/version.schema.json')
            $proof = [ordered]@{schemaVersion=1;contractId=$script:ContractId2;action='finish-output';outputId=$OutputId
                path=$path;folderIdentity=$identity;outputKind=$record.outputKind;task=$record.task;by=$record.by
                finalPath=$record.finalPath;finalExisted=$record.finalExisted;temporaryOnly=$record.temporaryOnly
                package=$package;policyHash=$policy.Hash;platformVersion=$version.version;verifiedAt=[DateTimeOffset]::UtcNow.ToString('o')}
            Write-VoidAgentJsonFile -Path $receiptPath -Value $proof | Out-Null
        }
        if ((Get-VoidAgentFileHash $paths.Policy) -ine $policy.Hash) { throw 'Policy changed. Retry under the current selection.' }
        $removal = Invoke-ItemRemoval $context ([pscustomobject]@{path=$path;identity=$identity}) "output-$OutputId" -OutputId $OutputId
        $status = if ($removal.outcome -in @('removed','resumed')) { 'released' } else { 'held' }
        return [pscustomobject]@{status=$status;path=$path;reason=$removal.reason;package=$package;receipt=$receiptPath}
    } finally { $lock.Dispose() }
}
