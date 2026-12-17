# A private active generation with one pinned fixture. Handlers can never publish.
Import-Module "$runtime\src\VoidAgent.Baseline\VoidAgent.Baseline.psm1" -Force
$baseline = "$root\baseline"
New-Folder "$baseline\sdk"
[IO.File]::WriteAllText("$baseline\sdk\payload.txt",'Sample SDK payload')
[IO.File]::WriteAllText("$baseline\proof.txt",'Synthetic payload, no product testing claim.')
[IO.File]::WriteAllText("$baseline\approval.txt",'Test-only selection of the local sample.')
[IO.File]::WriteAllText("$baseline\deny.ps1","throw 'No fixture operations.'")
Write-Json "$baseline\arguments.json" @{'$schema'='https://json-schema.org/draft/2020-12/schema';type='object';additionalProperties=$false;properties=@{}}
$deny = @{path='deny.ps1';sha256=Hash "$baseline\deny.ps1"}
$schema = @{path='arguments.json';sha256=Hash "$baseline\arguments.json"}
$operations = @(foreach ($kind in 'prepare','execute','publish') { @{id=$kind;kind=$kind;handler=$deny;argumentsSchema=$schema} })
$consumer = @{id='consumer';required=$true;artifactIds=@('sdk');sourceAnchor=$null;inspector=$deny;operations=$operations}
Write-Json "$baseline\policy.json" @{schemaVersion=1;contractId='void.baseline/1';scopeId='transition';storeKey='store';requiredEvidence=@('tests');consumers=@($consumer)}
Write-Json "$baseline\locations.json" @{schemaVersion=1;locations=@{store="$baseline\store";sdk="$baseline\sdk"}}
Write-Json "$baseline\input.json" @{
    schemaVersion=1;scopeId='transition';description='Offline fixture'
    artifacts=@(@{id='sdk';locationKey='sdk';files=@();dimensions=@{configuration='Release'};source=@{commit=$null;contentId=$null}})
    evidence=@(@{id='tests';path="$baseline\proof.txt"})
}
$options = @{PolicyPath="$baseline\policy.json";LocationsPath="$baseline\locations.json"}
$snapshot = New-VoidAgentBaselineSnapshot @options -CandidatePath "$baseline\input.json"
$null = Approve-VoidAgentBaseline @options -SnapshotId $snapshot.snapshotId -ApprovalReference "$baseline\approval.txt"
$active = Set-VoidAgentBaseline @options -SnapshotId $snapshot.snapshotId -ExpectedGeneration 0 -Reason 'Synthetic transition fixture'
if ($active.generation -ne 1) { throw 'Expected the first active generation.' }
Write-Json "$root\baseline-pin.json" @{snapshotId=$snapshot.snapshotId;generation=1}
$report.snapshotId = $snapshot.snapshotId
