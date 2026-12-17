[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LabRoot,
    [ValidateSet('CandidateVAW','FinalVAW','ReviewedVAW','ApprovedVAW')][string]$CandidateDirectory,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{12}$')][string]$RunId
)
. "$PSScriptRoot\..\Containment\Common.ps1"
$lab = Get-LabRoot $LabRoot
$sid = [Vaw.Lab.LabProcess]::Sid((Get-LabIdentity $lab))
$directory = Get-PlainLabPath "$lab\Evidence\compatibility"
$root = Get-LabChild $lab "$lab\Recovery\tr-$RunId"

function Get-EditionHash([string]$Path) {
    [Vaw.Lab.LabProcess]::CheckGrantTree($Path)
    $rows = foreach ($file in Get-ChildItem -Force -Recurse -File -LiteralPath $Path | Sort-Object FullName) {
        $hash = (Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant()
        "$([IO.Path]::GetRelativePath($Path,$file.FullName)) $hash"
    }
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($rows -join [char]10))))
}
function Get-HealthRows($Result) {
    foreach ($row in $Result.targets | Sort-Object id) {
        "$($row.id) $($row.type) $($row.ownerId) $($row.profileId) $($row.identityState) $($row.setup) $($row.platformVersion)"
    }
    foreach ($member in $Result.health.Keys | Sort-Object) {
        $status = $Result.health[$member]
        "$member $($status.status) $($status.mode) $($status.packages)"
        foreach ($agent in $status.catalogs | Sort-Object profile,agent) {
            "$($agent.profile) $($agent.agent) $($agent.complete) $($agent.count)"
        }
    }
}
$results = [ordered]@{}
$proof = [ordered]@{}
$elapsed = 0
foreach ($step in 'Prepare','Before','Interrupt','Resume','Upgrade','Candidate','Refresh','Return','After','Locator') {
    $receipts = @(Get-ChildItem -LiteralPath $directory -File -Filter "$RunId-$step-*-report.json")
    if ($receipts.Count -ne 1) { throw "Expected one receipt for $step." }
    $file = Get-PlainLabPath $receipts[0].FullName
    $output = Get-PlainLabPath ($file -replace '-report.json$','.json')
    $process = Get-Content -Raw -LiteralPath $output | ConvertFrom-Json -AsHashtable
    $actual = $process.StdOut | ConvertFrom-Json -Depth 60 -AsHashtable
    $reported = Get-Content -Raw -LiteralPath $file | ConvertFrom-Json -Depth 60 -AsHashtable
    $exit = if ($step -eq 'Interrupt') { 73 } else { 0 }
    if ($process.ContainerSid -ne $sid -or $process.TimedOut -or $process.ExitCode -ne $exit -or
        $actual.runId -cne $RunId -or $actual.stage -cne $step -or
        ($actual | ConvertTo-Json -Depth 60 -Compress) -cne ($reported | ConvertTo-Json -Depth 60 -Compress)) {
        throw "Inconsistent child receipt for $step."
    }
    $results[$step] = $actual
    $proof[$step] = @{sha256=(Get-FileHash -LiteralPath $output).Hash;exitCode=$process.ExitCode;pid=$process.Pid;elapsedMs=$process.ElapsedMs}
    $elapsed += $process.ElapsedMs
}
$acl = Get-Content -Raw -LiteralPath (Get-PlainLabPath "$directory\acl-$RunId.json") | ConvertFrom-Json -AsHashtable
if ($acl.sid -ne $sid -or $acl.before.Count -ne 2 -or $acl.failures.Count) { throw 'Invalid temporary grant receipt.' }
foreach ($folder in $acl.before.Keys) {
    if ($acl.before[$folder] -cne $acl.after[$folder] -or $acl.during[$folder] -ceq $acl.before[$folder]) {
        throw 'Registration permissions were not restored.'
    }
}
$pins = $results.Interrupt.pins
if ($CandidateDirectory) {
    $inputRoot = Get-LabChild $lab "$lab\BuildInputs\$CandidateDirectory"
    if ((Get-EditionHash $inputRoot) -cne $pins.input -or
        @($results.Values | Where-Object { $_['candidateDirectory'] -ine $CandidateDirectory }).Count) {
        throw 'The staged input changed or different candidates were used.'
    }
    foreach ($agent in 'codex','claude') {
        if (!$results.Refresh.freshAdapters[$agent].held -or $results.Refresh.freshAdapters[$agent].canMutate) {
            throw "Unqualified fresh adapter $agent."
        }
    }
    if ($CandidateDirectory -eq 'ApprovedVAW') {
        foreach ($owner in 'first','standalone-deployment-lab') {
            $options = $results.Candidate.editablePolicies[$owner]
            if ('versioning' -cnotin $options -or 'deployment' -in $options -or 'workspace-deployment' -in $options -or
                'worktree-closure' -in $options) { throw "Invalid editable policy options for $owner." }
        }
    }
}
foreach ($step in 'Resume','Upgrade','Refresh','Return') {
    $observed = $results[$step].pins
    if ($observed.prior -cne $pins.prior -or $observed.candidate -cne $pins.candidate -or $observed.input -cne $pins.input) {
        throw "Inconsistent pins at $step."
    }
}
$before = $results.Before
foreach ($step in 'Candidate','Refresh','After') {
    $sample = $results[$step]
    if ($sample.baseline.snapshotId -cne $before.baseline.snapshotId -or $sample.baseline.generation -ne $before.baseline.generation -or
        $sample.initialInventory -cne $before.initialInventory -or
        (($step -eq 'Refresh') -ne ($sample.secondaryInventory -cne $before.secondaryInventory)) -or
        (Compare-Object @(Get-HealthRows $before) @(Get-HealthRows $sample) -CaseSensitive)) { throw "Unexpected health drift at $step." }
}
if ($before.targets.Count -ne 12 -or $before.health.Count -ne 4 -or
    $results.Locator.registration.checks.installation.status -cne 'workspace_registered' -or
    $results.Locator.prior.markerPresent -or $results.Locator.candidate.markerPresent -or
    !$results.Candidate.administration.held -or !$results.Candidate.deployment.held -or
    (Get-EditionHash (Get-LabChild $lab "$root\VAW")) -cne $pins.prior -or
    (Get-EditionHash (Get-LabChild $lab "$root\next")) -cne $pins.candidate) {
    throw 'Incomplete rehearsal or runtime drift after restoration.'
}
$summary = [ordered]@{
    runId=$RunId; status='passed'; registrations=$before.targets.Count; sourceRechecked=[bool]$CandidateDirectory
    catalogs=($before.health.Values | ForEach-Object { $_.catalogs.Count } | Measure-Object -Sum).Sum
    baseline=$before.baseline; input=$pins.input; restored=$pins.prior; candidate=$pins.candidate
    elapsedMs=$elapsed; source=$results.Prepare.priorCommit; receipts=$proof
}
$summary | ConvertTo-Json -Depth 8 | Out-File -LiteralPath "$directory\$RunId-summary.json" -NoClobber
[pscustomobject]$summary
