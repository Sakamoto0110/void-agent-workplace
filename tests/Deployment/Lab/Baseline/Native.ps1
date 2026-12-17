[CmdletBinding()]
param([ValidateSet('activate','verify')][string]$Mode,[string]$Root,[int]$Generation)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if ($env:USERNAME -cne 'VawLab' -or $Root -cnotmatch '^V:\\(StandaloneProject|PixieEngineWorkspace)\\\.governance\\state\\rehearsal\\[a-z0-9-]+$') { throw 'Use lab state only' }
Import-Module 'V:\VAW\src\VoidAgent.Baseline\VoidAgent.Baseline.psm1' -Force -DisableNameChecking
function Write-Document($path,$value) {
    $text=$value|ConvertTo-Json -Depth 60
    if (Test-Path -LiteralPath $path) {
        if ([IO.File]::ReadAllText($path) -cne $text) { throw "Input changed at $path" }
    } else { [IO.File]::WriteAllText($path,$text) }
}
function Read-Document($path) { Get-Content -Raw -LiteralPath $path | ConvertFrom-Json -AsHashtable -Depth 60 }
$dir="$Root\native"
# The registered consumers are output projections. Do not let Git walk up to
# an enclosing source repository when fingerprinting their own immutable files.
$physical=[IO.Path]::GetFullPath((Join-Path $env:USERPROFILE '..\..'))
$env:GIT_CEILING_DIRECTORIES="$dir\clients;"+(Join-Path $physical ($dir.Substring(3)+'\clients'))
$policy=Read-Document "$Root\policy.json"
$scope=$policy.scope
$common=@{PolicyPath="$dir\policy.json";LocationsPath="$dir\locations.json"}
$plan="$dir\plan.json"
if (!(Test-Path "$dir\ready.json")){
    $inspector="$dir\Inspect.ps1"
    Copy-Item -LiteralPath "$PSScriptRoot\Inspect.ps1" -Destination $inspector
    $check=[ordered]@{path='Inspect.ps1';sha256=(Get-FileHash -LiteralPath $inspector).Hash.ToLowerInvariant()}
    $consumers=@(foreach ($c in $policy.consumers) {
        [ordered]@{id=$c.id;required=$true;artifactIds=$c.products;sourceAnchor=$null;inspector=$check;operations=@()}
    })
    Write-Document $common.PolicyPath ([ordered]@{schemaVersion=1;contractId='void.baseline/1';scopeId=$scope;storeKey='store';requiredEvidence=@();consumers=$consumers})
    $locations=[ordered]@{store="$dir\store"}
    foreach ($member in $policy.members) {
        foreach($label in 'a','b') {
            $slot=if($Root.EndsWith('\full01') -and $label -eq 'b'){'integrated'}else{$label}
            $path="$Root\slots\$slot\$($member.id)"
            [void][IO.Directory]::CreateDirectory($path)
            $locations["$label-$($member.id)"]=$path
        }
    }
    Write-Document $common.LocationsPath ([ordered]@{schemaVersion=1;locations=$locations})
    $recipes=@(foreach ($c in $policy.consumers) {
        $deps=@($c.products|Where-Object {$_ -cne $c.id})
        [ordered]@{id=$c.id;dependsOn=$deps;outputMode='registered'
            steps=@([ordered]@{id='adopt';kind='sync';operation=$null;arguments=[ordered]@{};retry='idempotent'})}
    })
    Write-Document $plan ([ordered]@{schemaVersion=1;contractId='void.baseline-propagation/1';scopeId=$scope
        policySha256=(Get-FileHash $common.PolicyPath).Hash.ToLowerInvariant();consumers=$recipes})
    Write-Document "$dir\ready.json" ([ordered]@{policy=(Get-FileHash $common.PolicyPath).Hash;plan=(Get-FileHash $plan).Hash;locations=(Get-FileHash $common.LocationsPath).Hash})
}
$pins=Read-Document "$dir\ready.json"
if ($pins.policy -cne (Get-FileHash $common.PolicyPath).Hash -or $pins.plan -cne (Get-FileHash $plan).Hash -or
    $pins.locations -cne (Get-FileHash $common.LocationsPath).Hash) { throw 'Baseline authority changed' }
$request=Read-Document "$dir\request-$Generation.json"
$label=$request.label
$link="$dir\link-$label.json"
if (!(Test-Path $link)) {
    if ($Mode -ne 'activate' -or $Generation -gt 2) { throw 'Missing prior native authorization' }
    $products=@(foreach ($item in $request.products) {
        [ordered]@{id=$item.id;locationKey="$label-$($item.id)";files=@();dimensions=[ordered]@{configuration='Release'}
            source=[ordered]@{commit=$item.commit;contentId=$null}}
    })
    $candidate="$dir\$label.json"
    Write-Document $candidate ([ordered]@{schemaVersion=1;scopeId=$scope;description=$request.identity;artifacts=$products;evidence=@()})
    $id=(New-VoidAgentBaselineSnapshot @common -CandidatePath $candidate).snapshotId
    $approval="$dir\approval-$label.json"
    Write-Document $approval ([ordered]@{authority='isolated-laboratory';scope=$scope;identity=$request.identity;snapshotId=$id})
    Approve-VoidAgentBaseline @common -SnapshotId $id -ApprovalReference $approval | Out-Null
    Write-Document $link ([ordered]@{identity=$request.identity;snapshotId=$id})
}
$binding=Read-Document $link
if ($binding.identity -cne $request.identity) { throw 'Reused native label' }
$actual=Get-VoidAgentBaseline @common
if ($Mode -eq 'activate' -and $actual.generation -eq ($Generation-1)) {
    Set-VoidAgentBaseline @common -SnapshotId $binding.snapshotId -ExpectedGeneration $actual.generation -Reason "Lab selection $Generation" | Out-Null
    $actual=Get-VoidAgentBaseline @common
}
if ($actual.snapshotId -cne $binding.snapshotId -or $actual.generation -ne $Generation) { throw 'Unexpected native selection' }
if ($Generation -eq 1 -and $Mode -eq 'activate'){
    foreach ($c in $policy.consumers){
        $folder="$dir\clients\$($c.id)"
        [void][IO.Directory]::CreateDirectory("$folder\output")
        Write-Document "$folder\source.json" $c
        $path="$dir\$($c.id).workspace.json"
        Write-Document $path ([ordered]@{schemaVersion=1;id=$c.id;consumerId=$c.id;root=$folder;purpose='current';snapshotId=$null
            dimensions=[ordered]@{configuration='Release'};outputRoots=@("$folder\output");projectionPath='.vaw/baseline.json'})
        Register-VoidAgentBaselineWorkspace @common -WorkspacePath $path | Out-Null
    }
}
if ($Mode -eq 'verify'){
    $receipt=Invoke-VoidAgentBaselinePropagation @common -PlanPath $plan -PlanSha256 $pins.plan.ToLowerInvariant() -ExpectedGeneration $Generation
    $receipt|ConvertTo-Json -Depth 60 | Set-Content -LiteralPath "$dir\propagation-$Generation-$([Guid]::NewGuid().ToString('N')).json"
    $actual=Get-VoidAgentBaseline @common
    if ($receipt.status -ne 'completed' -or $actual.propagation -ne 'fully-adopted') { throw 'Incomplete effective adoption' }
}
$actual|ConvertTo-Json -Depth 60|Set-Content -LiteralPath "$dir\$Mode-$Generation.json"
"Verified $Mode $Generation $($actual.snapshotId)"
