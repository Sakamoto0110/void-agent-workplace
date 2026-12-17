function Invoke-SetupCheck([hashtable]$Request,[int]$Expected=0) {
    $result = ($Request | ConvertTo-Json -Compress) | & pwsh -NoProfile -NonInteractive -File "$runtime\apps\Vaw.Setup\Support\setup-backend.ps1" -RuntimeRoot $runtime 2>&1
    if ($LASTEXITCODE -ne $Expected) { throw "Unexpected Setup exit. $result" }
    return ($result -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 48
}

function Test-Held([string]$Command,[string[]]$Params,[string]$Reason) {
    $result = & pwsh -NoProfile -NonInteractive -File $Command @Params 2>&1
    if (!$LASTEXITCODE -or ($result -join ' ') -notmatch $Reason) { throw "Unexpected hold result for $Command $Params. $result" }
    $report.rejections += @(($Params -join ' '))
}
$report.rejections = @()
if ($Stage -eq 'Locator') {
    . "$PSScriptRoot\Locator.ps1"
    return
}
$cli = "$runtime\vaw.ps1"
$pin = Read-Json "$root\baseline-pin.json"
$baseline = Invoke-Cli $cli @('baseline','status','-PolicyPath',"$root\baseline\policy.json",'-LocationsPath',"$root\baseline\locations.json")
if ($baseline.status -cne 'active' -or $baseline.snapshotId -cne $pin.snapshotId -or $baseline.generation -ne $pin.generation) {
    throw 'Baseline selection changed.'
}
$report.baseline = $pin
$inventory = Invoke-SetupCheck @{operation='list'}
if ($inventory.status -cne 'listed' -or $inventory.activations.Count -ne 12 -or $inventory.inspectionOnly -or
    @($inventory.activations | Where-Object { $_.status -cne 'resolved' -or !$_.registered }).Count) {
    throw ($inventory.activations | Select-Object id,status,message | ConvertTo-Json -Depth 4)
}
$report.targets = @($inventory.activations | Select-Object id,type,ownerId,profileId,platformVersion,childCount,identityState,setup)
foreach ($target in $inventory.activations) {
    if ($target.type -eq 'workspace') {
        if (!$target.installedSelection -or $target.childCount -ne 4) { throw "Invalid workspace $($target.id)." }
    } elseif ($target.identityState -cne 'verified' -or $target.profileId -cne $target.id) {
        throw "Invalid identity $($target.id)."
    }
}
$report.health = [ordered]@{}
foreach ($id in @($workspaceIds + $soloIds)) {
    $check = Invoke-Cli $cli @('check','-Id',$id)
    $catalogs = $check.checks.skills.catalogs
    $expected = if ($id -in $workspaceIds) { 8 } else { 2 }
    if ($check.status -cne 'working' -or $catalogs.Count -ne $expected -or
        @($catalogs | Where-Object { !$_.complete -or $_.count -lt 1 }).Count) { throw "Invalid catalogs at $id." }
    foreach ($profile in @($catalogs.profile | Sort-Object -Unique)) {
        $agentNames = @($catalogs | Where-Object profile -CEQ $profile | ForEach-Object agent)
        if (Compare-Object $agentNames $agents -CaseSensitive) { throw "Missing installed agent for $profile." }
    }
    $report.health[$id] = @{status=$check.status;mode=$check.context.mode;catalogs=$catalogs;packages=$check.checks.packages.status}
}
$activation = "$root\first\.governance\state\activation.json"
$selected = Read-Json $activation
$report.initialInventory = $selected.packageInventorySha256
$report.secondaryInventory = (Read-Json "$root\second\.governance\state\activation.json").packageInventorySha256
foreach ($verb in 'run','cancel','requalify') {
    Test-Held $cli @('deploy',$verb,'-ActivationPath',$activation,'-RepositoryPath',"$root\first\first-p1") 'held|hold|disabled'
}
foreach ($agent in $agents) {
    $entry = "$root\packages\prior\first\first-p1\$agent\project-binding\vaw.ps1"
    Test-Held $entry @('deploy','run','-ActivationPath',$activation) 'does not select|held|hold|disabled|unavailable|not available'
}
if ($Stage -eq 'Candidate') {
    $report.editablePolicies = [ordered]@{}
    foreach ($owner in 'first',$soloIds[0]) {
        $policy = Invoke-SetupCheck @{operation='policy';id=$owner;path="$root\$owner"}
        if ($policy.status -cne 'policy' -or 'versioning' -cnotin $policy.options -or
            'deployment' -in $policy.options -or 'workspace-deployment' -in $policy.options -or
            'worktree-closure' -in $policy.options) {
            throw "Setup offered a frozen policy or an incomplete list for $owner."
        }
        $report.editablePolicies[$owner] = $policy.options
    }
    $held = Invoke-Cli $cli @('deployment','status','-RepositoryPath',"$root\first")
    if (!$held.held -or $held.canMutate) { throw 'The candidate must retain the hold.' }
    $report.deployment = $held
    Test-Held $cli @('deployment','run','-RepositoryPath',"$root\first\first-p1") 'held|hold|disabled'
    $view = Invoke-SetupCheck @{operation='deployment-view';id='first';path="$root\first"}
    if (!$view.held) { throw 'The administration view must report the owner hold.' }
    $report.administration = $view
    $denied = Invoke-SetupCheck @{operation='deployment-action';id='first';path="$root\first";verb='run'} 1
    if ($denied.message -notmatch 'hold|disabled|unavailable') { throw 'Unexpected administration decision.' }
}
if (Get-ChildItem -LiteralPath $root -Recurse -Force -Directory -Filter '.local') { throw 'Unexpected disposable state.' }
