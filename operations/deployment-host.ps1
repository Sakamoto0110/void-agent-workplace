# Source-runtime entrypoint. Never load a host, approval or credential from a candidate.
function Get-VawDeploymentHost {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RuntimeRoot)
    $source=[IO.Path]::GetFullPath($RuntimeRoot)
    $record=Join-Path $source 'registry/deployment-host/current.json'
    if (!(Test-Path -LiteralPath $record -PathType Leaf)) { return $null }
    function Assert-OrdinaryHostFile([string]$Path) {
        $item=[IO.FileInfo]::new($Path)
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Linked agent host input.'}
        for ($parent=$item.Directory;$parent;$parent=$parent.Parent) {
            if ($parent.Name -eq '.local' -or ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Linked or disposable agent host.'}
        }
    }
    Assert-OrdinaryHostFile $record
    $pin=Get-Content -LiteralPath $record -Raw | ConvertFrom-Json -AsHashtable
    if ($pin.schemaVersion -isnot [long] -or $pin.schemaVersion -notin 1,2 -or
        $pin.revision -isnot [string] -or $pin.revision -cnotmatch '\A[0-9a-f]{40}\z' -or
        $pin.sha256 -isnot [string] -or $pin.sha256 -cnotmatch '\A[0-9a-f]{64}\z') {throw 'Invalid agent host selector.'}
    $dir=Join-Path $source 'tools/vaw/deployment/win-x64'
    # A v1 selection can still be inspected and migrated. Never search for a fallback.
    if ($pin.schemaVersion -eq 1) { $dir=Join-Path $dir $pin.revision }
    $exe=Join-Path $dir 'Vaw.Deployment.Agent.exe'
    Assert-OrdinaryHostFile $exe
    if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ine $pin.sha256) {throw 'Agent host changed.'}
    if ($pin.schemaVersion -eq 2 -and
        [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).ProductVersion -cnotlike "*+$($pin.revision)") {
        throw 'Agent host revision changed.'
    }
    return $exe
}

function Invoke-VawDeploymentHost {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RuntimeRoot,[Parameter(Mandatory)][string]$RepositoryPath,
        [Parameter(Mandatory)][ValidateSet('auth','prepare','execute')][string]$Command,
        [string]$Operation,[string]$PolicyPath,[string]$RequestPath,[string]$PlanSha256)
    $source=[IO.Path]::GetFullPath($RuntimeRoot)
    $exe=Get-VawDeploymentHost -RuntimeRoot $source
    if (!$exe) {throw 'Deployment execution requires an authorized installation host.'}
    $root=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($RepositoryPath))
    $owner=''
    if ($Command -ne 'auth') {
        Import-Module "$source/src/VoidAgent.Activation/VoidAgent.Activation.psm1" -Scope Local -DisableNameChecking
        $binding=Get-VoidAgentDeploymentBinding -InfrastructureRoot $source -Path $root
        if ($binding.state -cne 'bound') {throw 'A current local deployment binding is required.'}
        $owner=$binding.ownerId
        $selected=Get-VoidAgentLocalActivation -InfrastructureRoot $source -Id $owner
        if ($selected.status -cne 'resolved' -or $selected.root -ine $root) {
            throw "Select the registered owner '$owner' at '$($selected.root)' for the entire deployment."
        }
        if ($Operation -cnotin 'run','resume','retry','rollback','abort','supersede' -or !$PolicyPath -or !$RequestPath) {
            throw 'Use the exact operation with -PolicyPath and -RequestPath at the owner root.'
        }
        if ($Command -ne 'prepare' -and $PlanSha256 -cnotmatch '\A[a-f0-9]{64}\z') {throw 'Supply the current reviewed -PlanSha256.'}
    }
    $call=[ordered]@{command=$Command;runtime=$source;owner=$owner;selected=$root;operation=$Operation
        policyPath=([string]$PolicyPath).Replace('\','/');requestPath=([string]$RequestPath).Replace('\','/');digest=$PlanSha256
        shell=[Environment]::ProcessPath}
    # Escape non-ASCII input to preserve paths across console encodings.
    $call | ConvertTo-Json -Compress -EscapeHandling EscapeNonAscii | & $exe
}
