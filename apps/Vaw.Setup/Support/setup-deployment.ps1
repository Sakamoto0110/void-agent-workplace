# Setup reads existing journals without constructing a deployment writer or lease.
# Dispatch is unavailable in ordinary and inspection-only runtimes.
function Assert-SetupDeploymentPath([string]$Path) {
    if ($Path -notmatch '^[a-z]:[\\/]' -or $Path.Substring(2).Contains(':')) {
        throw 'Deployment inspection requires a local filesystem path.'
    }
    $current = [IO.Path]::GetPathRoot($Path)
    foreach ($component in [IO.Path]::GetFullPath($Path).Substring($current.Length).Split('\',[StringSplitOptions]::RemoveEmptyEntries)) {
        $current = [IO.Path]::Combine($current,$component)
        try { $attributes = [IO.File]::GetAttributes($current) }
        catch [IO.FileNotFoundException],[IO.DirectoryNotFoundException] { return }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked deployment paths are not supported.' }
    }
}

function Get-SetupDeploymentHash([byte[]]$Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Read-SetupDeploymentRecord([string]$Path) {
    Assert-SetupDeploymentPath $Path
    if ([IO.FileInfo]::new($Path).Length -gt 32MB) { throw 'Deployment record exceeds the Setup inspection limit.' }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $options = [Text.Json.JsonDocumentOptions]::new()
    if (!$options.PSObject.Properties['AllowDuplicateProperties']) {
        throw 'Use PowerShell with .NET 10 or newer to inspect deployment journals.'
    }
    $options.AllowDuplicateProperties = $false
    $document = [Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($bytes),$options)
    try {
        # Match Wire.Bytes on disk, including property order, escaping and timestamps.
        $data = $document.RootElement.GetRawText() | ConvertFrom-Json -AsHashtable -Depth 64 -DateKind String
        if ($data -isnot [Collections.IDictionary]) { throw 'Invalid deployment record.' }
        return @{data=$data; hash=(Get-SetupDeploymentHash $bytes)}
    } finally { $document.Dispose() }
}

function Read-SetupDeploymentAttempt([string]$Folder,[string]$Scope,[string]$Key,[string]$StoreRoot,
                                     [string]$RecoveryRoot=$StoreRoot) {
    if ($Key -cnotmatch '\A[a-z0-9][a-z0-9_-]{0,63}-[1-9][0-9]{0,3}\z') { throw 'Invalid deployment attempt key.' }
    $dir = [IO.Path]::Combine($Folder,$Key,'events')
    Assert-SetupDeploymentPath $dir
    $sequence = 0
    $digest = ''
    $events = @(foreach ($file in [IO.Directory]::GetFiles($dir,'*.json') | Sort-Object) {
        $sequence++
        if ([IO.Path]::GetFileName($file) -cne ('{0:d8}.json' -f $sequence)) { throw 'Deployment journal gap.' }
        $item = Read-SetupDeploymentRecord $file
        $entry = $item.data
        $state = $entry.data
        $inputRecord = $state.request
        if ($entry.sequence -isnot [long] -or $entry.sequence -ne $sequence -or
            $entry.previous -isnot [string] -or $entry.previous -cne $digest -or
            $inputRecord.id -isnot [string] -or $inputRecord.attempt -isnot [long] -or
            "$($inputRecord.id)-$($inputRecord.attempt)" -cne $Key -or $inputRecord.key -cne $Key -or
            $state.policy.scope -cne $Scope -or !$entry.at -or !$entry.event -or !$state.status -or !$state.phase) {
            throw 'Deployment journal sequence, digest or identity mismatch.'
        }
        $digest = $item.hash
        @{sequence=$sequence; event=$entry.event; at=$entry.at; status=$state.status; phase=$state.phase}
    })
    if (!$sequence) { throw 'The deployment journal has no readable event.' }
    $verified = $false
    if ($StoreRoot) {
        $address = [IO.Path]::GetRelativePath($StoreRoot,[IO.Path]::Combine($Folder,$Key)).Replace('\','/')
        if ([IO.Path]::IsPathRooted($address) -or $address.StartsWith('../')) { throw 'The journal is outside its expected store.' }
        $name = Get-SetupDeploymentHash ([Text.Json.JsonSerializer]::SerializeToUtf8Bytes[string]($address))
        $marker = [IO.Path]::Combine($RecoveryRoot,'Recovery','deployment','watermarks',"$name.json")
        Assert-SetupDeploymentPath $marker
        if ([IO.File]::Exists($marker)) {
            $mark = (Read-SetupDeploymentRecord $marker).data
            # Store.Journal tolerates interruption just before its watermark write.
            # Never offer mutation from the unanchored tail even in that case.
            $verified = $mark.sequence -is [long] -and $mark.sequence -eq $sequence -and $mark.hash -ceq $digest
            if (!$verified -and !($mark.sequence -is [long] -and $mark.sequence + 1 -eq $sequence -and $mark.hash -ceq $entry.previous)) {
                throw 'The deployment journal differs from its durable watermark.'
            }
        } elseif ($sequence -gt 1) { throw 'Missing deployment journal watermark.' }
    }
    return @{key=$Key; at=$entry.at; phase=$state.phase; status=$state.status; digest=$digest; verified=$verified; state=$state; events=$events}
}

function Get-SetupDeploymentAccess([string]$RuntimeRoot) {
    # Only the host supplies the selected VAW root. Neither a project journal
    # nor the desktop request can release the owner hold or authorize a writer.
    $held = $true
    if ($RuntimeRoot -and [IO.Path]::IsPathFullyQualified($RuntimeRoot)) {
        try {
            $freeze = Test-VoidAgentCapabilityFreeze -Capability deployment -RuntimeRoot $RuntimeRoot
            if ($freeze -is [bool]) { $held = $freeze }
        } catch { $held = $true }
    }
    [ordered]@{
        held=$held; canMutate=$false
        hostedExecution=if ($held) { 'held' } else { 'not_configured' }
        reason=if ($held) { 'Owner hold. Deployment operations are blocked. Inspection remains available.' }
               else { 'Owner hold released. Deployment requires installation authority. Inspection remains available.' }
    }
}

function Read-SetupDeploymentView([string]$Root,[string]$Scope,[string]$Key,[string]$StoreRoot,[string]$RuntimeRoot,
                                  [string]$RecoveryRoot=$StoreRoot) {
    $folder = [IO.Path]::Combine($Root,'.governance','state','deployments')
    Assert-SetupDeploymentPath $folder
    $view = Get-SetupDeploymentAccess $RuntimeRoot
    $view.status='deployment-view'
    $view.scope=$Scope
    $view.attempts=@()
    $view.verified=$false
    $choice = $null
    if ([IO.Directory]::Exists($folder)) {
        $rows = @(foreach ($dir in [IO.Directory]::GetDirectories($folder)) {
            $name = [IO.Path]::GetFileName($dir)
            $item = Read-SetupDeploymentAttempt $folder $Scope $name $StoreRoot $RecoveryRoot
            if ($Key -ceq $name -or (!$Key -and (!$choice -or [DateTimeOffset]$item.at -gt [DateTimeOffset]$choice.at))) { $choice=$item }
            @{key=$name; status=$item.status; phase=$item.phase; at=$item.at}
        })
        $view.attempts = @($rows | Sort-Object { [DateTimeOffset]$_.at } -Descending)
    }
    if (!$choice -and $Key) { throw 'The selected deployment attempt is no longer available.' }
    if ($choice) {
        foreach ($field in 'state','events','key','digest','verified') { $view[$field]=$choice[$field] }
        if (!$choice.verified) { $view.reason += ' The journal has no verified final watermark.' }
    }
    return $view
}

function Invoke-SetupDeployment {
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$Request,
        [Parameter(Mandatory)][Collections.IDictionary]$Target,
        [Parameter(Mandatory)][bool]$InspectionOnly,
        [string]$StoreRoot,
        [scriptblock]$TestGateway,
        [string]$RuntimeRoot
    )
    if ($Request.operation -cnotin 'deployment-view','deployment-action' -or $Request.apply -or
        $Request.id -isnot [string] -or $Request.id -cne $Target.id -or $Request.path -isnot [string] -or
        $Request.path -ine $Target.root -or $Target.status -cne 'resolved' -or $Target.ownerId) {
        throw 'Refresh the deployment owner before continuing.'
    }
    if ($Request.Contains('key') -and ($Request.key -isnot [string] -or
        $Request.key -cnotmatch '\A[a-z0-9][a-z0-9_-]{0,63}-[1-9][0-9]{0,3}\z')) { throw 'Invalid attempt key.' }
    # Agent journals live with the owner. Their watermarks belong to VAW.
    # The isolated campaign supplies its own combined store explicitly.
    $recoveryRoot = $StoreRoot
    if (!$StoreRoot -and $RuntimeRoot -and $Target['deploymentBinding'].state -ceq 'bound') {
        $StoreRoot = [IO.Path]::TrimEndingDirectorySeparator($Target.root)
        if ($Target.type -ceq 'project') { $StoreRoot = [IO.Path]::GetDirectoryName($StoreRoot) }
        $recoveryRoot = Join-Path $RuntimeRoot 'registry/deployment-host'
    }
    $view = Read-SetupDeploymentView $Target.root $Target.id $Request.key $StoreRoot $RuntimeRoot $recoveryRoot
    if ($Target['deploymentBinding']) {
        $view.localBinding=$Target.deploymentBinding
        if (!$view.held -and $view.localBinding.state -ceq 'bound') {
            $view.reason='Agent host not configured. Sign-in alone cannot authorize a deployment.'
            $reader = Join-Path $RuntimeRoot 'operations/deployment-host.ps1'
            if ([IO.File]::Exists($reader)) {
                try {
                    Assert-SetupDeploymentPath $reader
                    . $reader
                    if (Get-VawDeploymentHost -RuntimeRoot $RuntimeRoot) {
                        $view.hostedExecution='github_cli'
                        $view.reason='Setup shows deployment history. Agents need approval for each deployment, even when signed in.'
                    }
                } catch {
                    $view.reason='Could not verify the deployment agent host. Check the VAW installation.'
                }
            }
            if ($view.key -and !$view.verified) { $view.reason+=' The journal has no verified final watermark.' }
        } elseif (!$view.held -and $view.localBinding.state -ceq 'stale') {
            $view.reason='Review the local binding. The registered owner or membership has changed.'
        }
    }
    # The packaged backend never supplies this callback. No request property,
    # CLI option or environment variable can turn on dispatch in production.
    if (!$TestGateway -or $InspectionOnly -or $Target.paused -or !$Target.skillsEnabled) {
        if ($Request.operation -ceq 'deployment-action') { throw $view.reason }
        return $view
    }
    $fresh = & $TestGateway 'view' $Target.id $view.key $null
    if ($fresh.status -cne 'deployment-view' -or $fresh.scope -cne $Target.id -or $fresh.key -cne $view.key -or
        $fresh.digest -cne $view.digest -or !$view.verified -or $fresh.verified -isnot [bool] -or !$fresh.verified) {
        throw 'The simulator and the local deployment journal disagree. Refresh the attempt.'
    }
    if ($Request.operation -ceq 'deployment-view') { return $fresh }
    $verb = $Request.verb
    if ($verb -isnot [string] -or $verb -cnotin 'retry','resume','abort','rollback' -or
        $fresh.held -isnot [bool] -or $fresh.held -or $fresh.canMutate -isnot [bool] -or !$fresh.canMutate -or
        $fresh.hostedExecution -cne 'simulated' -or $fresh.actions[$verb].enabled -isnot [bool] -or
        !$fresh.actions[$verb].enabled -or ($verb -ceq 'rollback' -and !$fresh.preview.Count) -or
        $Request.key -cne $fresh.key -or $Request.digest -isnot [string] -or
        $Request.digest -cnotmatch '\A[0-9a-f]{64}\z' -or $Request.digest -cne $fresh.digest) {
        throw 'Deployment operation unavailable or the reviewed revision has changed.'
    }
    & $TestGateway $verb $Target.id $Request.key $Request.digest
}
