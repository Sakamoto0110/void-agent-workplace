# This is a rehearsal on a dedicated private clone. Every rename has a
# known source, a missing target and a verified lab-only parent.
function Get-TreeHash([string]$Folder) {
    $files = Get-Files $Folder
    $rows = foreach ($path in $files.Keys) { "$([IO.Path]::GetRelativePath($Folder,$path)) $($files[$path])" }
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($rows -join [char]10))))
}
function Move-Edition([string]$From,[string]$To,[string]$Expected) {
    Assert-Plain $From
    if ($From -notin $runtime,$previous,$next -or $To -notin $runtime,$previous,$next -or
        [IO.Path]::Exists($To) -or (Get-TreeHash $From) -cne $Expected) { throw "Unexpected edition at $From or $To." }
    [IO.Directory]::Move($From,$To)
    if ((Get-TreeHash $To) -cne $Expected) { throw "Changed content after placement at $To." }
}
function Set-Edition([string]$Current,[string]$Destination) {
    $parent = "$root\second\.governance\state"
    Assert-Plain $parent
    $file = "$parent\activation.json"
    $old = "$root\packages\$Current\second\selection.json"
    $new = "$root\packages\$Destination\second\selection.json"
    foreach ($target in $file,$old,$new) { Assert-Plain $target }
    if ((Hash $file) -cne (Hash $old)) { throw 'Unexpected secondary selector.' }
    $temporary = "$parent\activation-$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::Copy($new,$temporary)
    [IO.File]::Move($temporary,$file,$true)
    if ((Hash $file) -cne (Hash $new)) { throw 'Selector placement did not preserve its identity.' }
}
$journal = "$root\transition.json"
$source = "V:\BuildInputs\$CandidateDirectory"
if ($Stage -eq 'Interrupt') {
    Copy-Tree $source $next
    foreach ($capability in 'worktree-closure','workspace-deployment') {
        $path = "policies\frozen-capabilities\$capability"
        if ((Hash "$next\$path") -cne (Hash "$runtime\$path")) { throw 'Freeze marker mismatch.' }
    }
    foreach ($profile in $soloIds + @('first-p1','first-p2','first-p3','first-p4','second-p1','second-p2','second-p3','second-p4')) {
        Copy-Tree "$runtime\profiles\$profile" "$next\profiles\$profile"
    }
    Copy-Tree "$runtime\registry" "$next\registry"
    Copy-Tree "$runtime\installations" "$next\installations"
    $pin = [ordered]@{prior=Get-TreeHash $runtime;candidate=Get-TreeHash $next;input=Get-TreeHash $source}
    if ($pin.prior -ceq $pin.candidate) { throw 'Expected distinguishable generations.' }
    Write-Json $journal $pin
    Move-Edition $runtime $previous $pin.prior
    $report.intent = 'Interrupted after retaining prior, before candidate placement'
    $report.pins = $pin
    return
}
$pin = Read-Json $journal
$report.pins = $pin
switch ($Stage) {
    'Resume' {
        if ([IO.Path]::Exists($runtime) -or (Get-TreeHash $next) -cne $pin.candidate) { throw 'Unexpected recovery state.' }
        Move-Edition $previous $runtime $pin.prior
        $report.outcome = 'Restored prior edition at the same path in a fresh process'
    }
    'Upgrade' {
        if ((Get-TreeHash $source) -cne $pin.input -or (Get-TreeHash $next) -cne $pin.candidate) { throw 'Candidate drift.' }
        Move-Edition $runtime $previous $pin.prior
        Move-Edition $next $runtime $pin.candidate
        $report.outcome = 'Prior selectors and adapters retained under new runtime'
    }
    'Refresh' {
        if ((Get-TreeHash $runtime) -cne $pin.candidate) { throw 'Runtime drift.' }
        . "$PSScriptRoot\Packages.ps1"
        Import-Module "$runtime\src\VoidAgent.Adapters\VoidAgent.Adapters.psm1" -Force
        New-WorkspaceSelection 'second' 'candidate'
        Set-Edition 'prior' 'candidate'
        $old = Read-Json "$root\packages\prior\second\inventory.json"
        $new = Read-Json "$root\packages\candidate\second\inventory.json"
        foreach ($file in $old.files.Keys) {
            $other = $file.Replace('\prior\','\candidate\')
            if ($file.EndsWith('\scripts\inspect.ps1') -and $new.files[$other] -ceq $old.files[$file]) {
                throw 'The previous inspection script was unexpectedly reused.'
            }
        }
        . "$PSScriptRoot\Check.ps1"
        $report.freshAdapters = [ordered]@{}
        foreach ($agent in $agents) {
            $binder = "$root\packages\candidate\second\second-p1\$agent\project-binding"
            $project = "$root\second\second-p1"
            if ((Hash "$binder\scripts\deployment.ps1") -cne (Hash "$runtime\scripts\deployment.ps1")) {
                throw 'The new adapter did not receive the candidate deployment reader.'
            }
            foreach ($kind in 'policy','request') {
                $schema = "schemas\platform\deployment-$kind.schema.json"
                if ((Hash "$binder\scripts\runtime\$schema") -cne (Hash "$runtime\$schema")) {
                    throw "Stale $kind schema in $agent package."
                }
            }
            $entry = "$binder\vaw.ps1"
            $status = Invoke-Cli $entry @('deployment','status','-RepositoryPath',$project)
            if (!$status.held -or $status.canMutate -or $status.contract -cne 'deployment/1') {
                throw "Unexpected deployment status from $agent."
            }
            Test-Held $entry @('deployment','run','-RepositoryPath',$project) 'held|hold|disabled'
            Test-Held "$binder\scripts\deployment.ps1" @('-Action','run','-RepositoryPath',$project) 'held|hold|disabled'
            Test-Held $entry @('deploy','run','-ActivationPath',"$root\second\.governance\state\activation.json") 'does not select|held|hold|disabled|unavailable|not available'
            if (Test-Path -LiteralPath "$project\.governance\state\deployments") { throw 'Deployment inspection created a store.' }
            $report.freshAdapters[$agent] = $status
        }
    }
    'Return' {
        if ((Get-TreeHash $previous) -cne $pin.prior -or (Get-TreeHash $runtime) -cne $pin.candidate) { throw 'Runtime drift.' }
        Set-Edition 'candidate' 'prior'
        Move-Edition $runtime $next $pin.candidate
        Move-Edition $previous $runtime $pin.prior
        $report.outcome = 'Prior runtime and selectors restored'
    }
}
