[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Action,
    [string]$RepositoryPath=(Get-Location).Path,
    [string]$PolicyPath,
    [string]$RequestPath,
    [string]$DeploymentId,
    [string]$Operation,
    [string]$PlanSha256
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if ($Action -eq 'status' -and ($PolicyPath -or $RequestPath)) { throw 'Use plan to inspect a policy or candidate.' }
if ([IO.Path]::GetFullPath($RepositoryPath) -match '^[\\/]{2}') {throw 'A local repository root is required.'}
$root=[IO.Path]::GetFullPath($RepositoryPath)
$runtime=Split-Path -Parent $PSScriptRoot
$sourceRoot=$runtime
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'runtime/version.json') -PathType Leaf) {
    $runtime=Join-Path $PSScriptRoot 'runtime'
    $sourceRoot=(Get-Content -LiteralPath "$PSScriptRoot/../runtime.json" -Raw | ConvertFrom-Json).sourceRoot
}
Import-Module (Join-Path $runtime 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -Scope Local -DisableNameChecking
$held=Test-VoidAgentCapabilityFreeze -Capability deployment -RuntimeRoot $runtime
# Only a source-runtime host can consume a separately reviewed operation.
$hostScript=Join-Path $sourceRoot 'operations/deployment-host.ps1'
if ($Action -notin 'status','plan') {
    if ($held -and $Action -ne 'auth') { throw 'Owner hold. All deployment mutations are disabled.' }
    if ($Action -cnotin 'auth','prepare','run','resume','retry','abort','rollback','supersede' -or
        !(Test-Path -LiteralPath $hostScript -PathType Leaf)) {
        throw 'Deployment execution requires an authorized installation host. Approval is a separate owner operation.'
    }
    if ($DeploymentId -or ($Action -ne 'prepare' -and $Operation) -or
        ($Action -eq 'auth' -and ($PolicyPath -or $RequestPath -or $PlanSha256)) -or
        ($Action -eq 'prepare' -and $PlanSha256)) { throw 'Unexpected argument for the requested action.' }
    . $hostScript
    $command=if ($Action -in 'auth','prepare') { $Action } else { $Operation=$Action; 'execute' }
    if ($Action -eq 'prepare' -and !$Operation) { $Operation='run' }
    $call=@{RuntimeRoot=$sourceRoot;RepositoryPath=$root;Command=$command;Operation=$Operation
        PolicyPath=$PolicyPath;RequestPath=$RequestPath;PlanSha256=$PlanSha256}
    Invoke-VawDeploymentHost @call
    exit $LASTEXITCODE
}
if ($PlanSha256 -or $Operation) { throw 'Use deployment prepare for an exact operation.' }
function Resolve-Input([string]$Relative,[switch]$Legacy,[switch]$Manifest){
    if ([IO.Path]::IsPathRooted($Relative) -or $Relative -match '[:*?<>|"\x00-\x1f]' -or
        ($Manifest -and $Relative.Contains('\'))) { throw 'Expected a repository-relative path' }
    $p=$root
    foreach ($part in ($Relative -split '[\\/]')){
        if (!$part -or $part.Length -gt 255 -or $part -in '.','..','.git' -or
            ($part -ieq '.local' -and !($Legacy -and $p -eq $root)) -or $part -ne $part.Trim() -or $part.EndsWith('.') -or
            $part -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)') {throw 'Invalid path component'}
        $p=[IO.Path]::Combine($p,$part)
        try { $attrs=[IO.File]::GetAttributes($p) }
        catch [IO.FileNotFoundException],[IO.DirectoryNotFoundException] { continue }
        if ($attrs -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked input' }
    }
    $p
}
function Get-DeploymentDigest([byte[]]$Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}
function Read-DeploymentDocument([string]$File,[string]$Kind) {
    if ([IO.FileInfo]::new($File).Length -gt 32MB) { throw 'Deployment document exceeds the preview size limit.' }
    $bytes=[IO.File]::ReadAllBytes($File)
    $options=[Text.Json.JsonDocumentOptions]::new()
    if (!$options.PSObject.Properties['AllowDuplicateProperties']) { throw 'Use PowerShell with .NET 10 or newer for strict deployment previews.' }
    $options.AllowDuplicateProperties=$false
    $document=[Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($bytes),$options)
    try {
        $node=$document.RootElement
        $json=$node.GetRawText()
        if ($Kind -in 'policy','request' -and !(Test-Json -Json $json -SchemaFile "$runtime/schemas/platform/deployment-$Kind.schema.json")) {
            throw "Invalid $Kind"
        }
        $value=$json|ConvertFrom-Json -AsHashtable -Depth 64 -DateKind String
        if ($value -isnot [Collections.IDictionary]) { throw "Invalid $Kind" }
        $record=@{value=$value;digest=(Get-DeploymentDigest $bytes)}
        if ($Kind -eq 'policy') {
            $record.canonical=Get-DeploymentDigest ([Text.Json.JsonSerializer]::SerializeToUtf8Bytes[Text.Json.JsonElement]($node))
        }
        if ($Kind -eq 'event') {
            $state=$node.GetProperty('data')
            $record.policy=Get-DeploymentDigest ([Text.Encoding]::UTF8.GetBytes($state.GetProperty('policy').GetRawText()))
            $record.request=Get-DeploymentDigest ([Text.Encoding]::UTF8.GetBytes($state.GetProperty('request').GetRawText()))
            $record.snapshot=Get-DeploymentDigest ([Text.Encoding]::UTF8.GetBytes($state.GetProperty('prior').GetProperty('snapshot').GetRawText()))
        }
        return $record
    } finally { $document.Dispose() }
}
function Assert-DeploymentId([string]$Value) {
    if ($Value -cnotmatch '\A[a-z0-9][a-z0-9_-]{0,63}\z' -or $Value -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])$') {
        throw 'Invalid deployment identifier.'
    }
}
function Assert-DeploymentBranch([string]$Value) {
    if ($Value -cnotmatch '\A[a-zA-Z0-9_][a-zA-Z0-9._/-]{0,190}\z' -or $Value.Contains('..') -or
        $Value.EndsWith('.') -or @($Value.Split('/') | Where-Object {!$_ -or $_.StartsWith('.') -or $_ -match '\.lock$'}).Count) {
        throw 'Unsafe deployment branch.'
    }
}
function Assert-DeploymentNames([string[]]$Names,[string]$Kind) {
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $Names) {
        if ([string]::IsNullOrWhiteSpace($name) -or !$seen.Add($name)) { throw "Invalid or duplicate $Kind." }
    }
}
function Get-MemberCiWait($Member) {
    $defaults=[ordered]@{
        progressSeconds=1800;warningSeconds=3600;missingSeconds=900
        queueSeconds=21600;runSeconds=21600;unavailableSeconds=900
    }
    if (!$Member.Contains('ciWait')) {return $defaults}
    $wait=$Member.ciWait
    if (($wait.Keys -join ',') -cne ($defaults.Keys -join ',')) {
        throw "Expected canonical CI wait fields for $($Member.id)."
    }
    foreach ($field in $defaults.Keys) {
        if ($wait[$field] -isnot [long]) {throw "Expected an integer for ciWait.$field."}
    }
    if ($wait.progressSeconds -ge $wait.warningSeconds -or $wait.warningSeconds -gt $wait.runSeconds) {
        throw "Invalid CI wait thresholds for $($Member.id)."
    }
    $wait
}
function Assert-DeploymentPolicyWire($Document) {
    $p=$Document.value
    $orders=@(
        ($p.Keys -join ',') -ceq 'contractId,scope,mode,revision,members,consumers,recipes,maxRetries,timeoutSeconds,allowedEffects,membership,parentWorkspace'
        foreach ($member in $p.members) {
            $fields='id,repository,sourceBranch,remote,baseBranch,mergeMethod,package,dependsOn,checks,platforms,configurations,tests,ciExemption'
            if ($member.Contains('ciWait')) { $fields+=',ciWait' }
            if ($member.Contains('retainRelease')) {
                $fields+=',retainRelease'
                ($member.retainRelease.Keys -join ',') -ceq 'id,tag,version,commit'
            }
            ($member.Keys -join ',') -ceq $fields
            foreach ($check in $member.checks) { ($check.Keys -join ',') -ceq 'name,publisher,workflow' }
        }
        foreach ($consumer in $p.consumers) { ($consumer.Keys -join ',') -ceq 'id,products' }
        foreach ($recipe in $p.recipes) { ($recipe.Keys -join ',') -ceq 'path,sha256' }
    )
    if ($orders -contains $false -or $Document.canonical -cne $Document.digest) {
        throw 'Request preview requires the exact canonical policy bytes emitted by Wire.Bytes.'
    }
}
function Get-HistoricalReports {
    $path='.local/vaw/workspace-deployments'
    $legacy=Resolve-Input $path -Legacy
    if (![IO.Directory]::Exists($legacy)) {return}
    foreach ($dir in [IO.Directory]::GetDirectories($legacy)) {
        $key=[IO.Path]::GetFileName($dir)
        $entry=[ordered]@{key=$key; status='unknown'; verified=$false; needsReview=$true}
        try {
            $file=Resolve-Input "$path/$key/state.json" -Legacy
            $record=Read-DeploymentDocument $file legacy
            $data=$record.value
            if ($data.contractId -cne 'void.workspace-deployment/1' -or $data.id -cne $key -or
                $data.status -cnotmatch '\A[a-z_]{1,48}\z') { throw 'Unknown historical record.' }
            $entry.status=$data.status
            $entry.digest=$record.digest
            $entry.needsReview=$data.status -cnotin 'completed','cancelled'
        } catch { $entry.status='unreadable' }
        $entry
    }
}
if (!(Test-Path -LiteralPath $root -PathType Container)) {throw 'Directory required'}
for ($d=[IO.DirectoryInfo]::new($root); $d; $d=$d.Parent) {
    if ($d.Name -eq '.local' -or ($d.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Unsupported root'}
}
$store=Resolve-Input '.governance/state/deployments'
$history=@()
$historyUnavailable=$false
try { $history=@(Get-HistoricalReports) } catch { $historyUnavailable=$true }
$result=[ordered]@{contract='deployment/1';held=$held;canMutate=$false
    status=if ($held) {'held'} else {'not_configured'}
    reason=if ($held) {'Independent owner hold. GitHub delivery is disabled. Inspection is local only.'}
           else {'Owner hold released. Execution requires a configured installation host and approval for the exact request.'}
    hostedExecution=if ($held) {'held'} else {'not_configured'}
    legacyRecordsPresent=($history.Count -gt 0);legacyRecords=$history;legacyUnavailable=$historyUnavailable
    reconciliationRequired=($historyUnavailable -or @($history|Where-Object needsReview).Count -gt 0)
    attempts=@();verified=$false}
$result.localBinding=@{state='unbound'}
if ([IO.Directory]::Exists([IO.Path]::Combine($sourceRoot,'registry','deployment'))) {
    Import-Module "$runtime/src/VoidAgent.Activation/VoidAgent.Activation.psm1" -DisableNameChecking -Scope Local
    $result.localBinding=Get-VoidAgentDeploymentBinding -InfrastructureRoot $sourceRoot -Path $root
    if (!$held -and $result.localBinding.state -ceq 'bound') {
        $result.status='local_bound'
        $result.reason='Local installation bound. Install a deployment host and approve an exact operation.'
        if (Test-Path -LiteralPath $hostScript -PathType Leaf) {
            . $hostScript
            if (Get-VawDeploymentHost -RuntimeRoot $sourceRoot) {
                $result.hostedExecution='github_cli'
                $result.reason='Use deployment auth to check GitHub CLI, then prepare the exact operation for owner approval.'
                $result.agentActions=@('auth','prepare','run','resume','retry','rollback','abort','supersede')
                $registration=Get-Content -LiteralPath (Join-Path $sourceRoot "registry/deployment/$($result.localBinding.ownerId).json") -Raw|ConvertFrom-Json -AsHashtable
                $config=Join-Path $registration.root '.governance/state/deployment-config'
                $result.agentPrerequisites=[ordered]@{
                    ownerRoot=$registration.root
                    requestPrefix=('{0}-{1}-' -f $registration.ownerId.Length,$registration.ownerId)
                    missingFiles=@(foreach ($item in 'github.json','installation.ps1') {
                        if (![IO.File]::Exists((Join-Path $config $item))) { $item }
                    })
                    requiresRecoverableStableRelease=$true;bootstrapSupported=$false
                    requiresProtectedBase=$true;remoteState='unchecked'
                }
            }
        }
    } elseif (!$held -and $result.localBinding.state -ceq 'stale') {
        $result.status='binding_review_required'
        $result.reason='The local binding no longer matches the installation. Review its owner and members.'
    }
}
$attemptPattern='\A[a-z0-9][a-z0-9_-]{0,63}-[1-9][0-9]{0,3}\z'
if ($DeploymentId -and $DeploymentId -cnotmatch $attemptPattern) {throw 'Invalid attempt'}
if (Test-Path -LiteralPath $store -PathType Container){
    $result.attempts=@(foreach ($folder in Get-ChildItem -LiteralPath $store -Directory -Force){
        if ($DeploymentId -and $folder.Name -cne $DeploymentId) {continue}
        if ($folder.Name -cnotmatch $attemptPattern) {throw 'Invalid attempt directory'}
        $events=Resolve-Input ".governance/state/deployments/$($folder.Name)/events"
        $chain=''
        $count=0
        $files=if ([IO.Directory]::Exists($events)) {Get-ChildItem -LiteralPath $events -Filter '*.json' -File -Force | Sort-Object Name}
        foreach ($entry in $files) {
            $count++
            if ($entry.Name -cne ('{0:d8}.json' -f $count) -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Journal gap or link'}
            $item=Read-DeploymentDocument $entry.FullName event
            $row=$item.value
            $request=$row.data.request
            if ($count -eq 1) { $requestDigest=$item.request }
            if ($row.sequence -isnot [long] -or $row.sequence -ne $count -or $row.previous -isnot [string] -or
                $row.previous -cne $chain -or $request.key -cne $folder.Name -or
                "$($request.id)-$($request.attempt)" -cne $folder.Name -or $requestDigest -cne $item.request -or
                $request.policyHash -cne $item.policy -or $request.previousSnapshot -cne $item.snapshot -or
                $request.expectedGeneration -ne $row.data.prior.generation -or
                $row.data.policy.scope -cne $row.data.prior.snapshot.scope) {throw 'Invalid journal chain or stale receipt'}
            $chain=$item.digest
        }
        if (!$count) {
            # An interruption can leave an empty folder between the private
            # first intent and the atomic publication of its first event.
            if ($result.hostedExecution -ceq 'github_cli' -and $result.localBinding.state -ceq 'bound') {
                $prefix=if ($result.localBinding.mode -eq 'project') { [IO.Path]::GetFileName([IO.Path]::TrimEndingDirectorySeparator($root))+'/' } else { '' }
                $address=$prefix+'.governance/state/deployments/'+$folder.Name
                $tag=Get-DeploymentDigest ([Text.Json.JsonSerializer]::SerializeToUtf8Bytes[string]($address))
                $recovery=Join-Path $sourceRoot 'registry/deployment-host/Recovery/deployment'
                $pending=Join-Path $recovery "pending-watermarks/$tag.json"
                if ([IO.File]::Exists($pending) -and ![IO.File]::Exists((Join-Path $recovery "watermarks/$tag.json"))) {
                    $proof=Get-Content -LiteralPath $pending -Raw|ConvertFrom-Json -AsHashtable
                    if ($proof.sequence -eq 1 -and $proof.previous -ceq '' -and $proof.hash -cmatch '\A[0-9a-f]{64}\z') {continue}
                }
            }
            throw 'Missing deployment history'
        }
        $attempt=@{key=$folder.Name;phase=$row.data.phase;status=$row.data.status;error=$row.data.error
            outstanding=$row.data.intent;digest=$chain;events=$count;at=$row.at;scope=$row.data.policy.scope
            verified=$false; chainContinuous=$true; policyHash=$item.policy;requestDigest=$requestDigest}
        foreach ($name in 'ciWaits','nextCiPollAt') {
            if ($row.data.Contains($name)) { $attempt[$name]=$row.data[$name] }
        }
        $attempt
    })
}
if ($DeploymentId -and !$result.attempts.Count) {throw 'Unknown attempt'}
if ($Action -eq 'plan'){
    if (!$PolicyPath) {throw 'Specify a repository-relative -PolicyPath'}
    $document=Read-DeploymentDocument (Resolve-Input $PolicyPath) policy
    $p=$document.value
    Assert-DeploymentId $p.scope
    foreach ($field in 'revision','maxRetries','timeoutSeconds') {
        if ($p[$field] -isnot [long]) {throw "Expected an integer for $field."}
    }
    $ids=@($p.members.id)
    if ($p.mode -eq 'project' -and ($ids.Count -ne 1 -or $p.scope -cne $ids[0])) {throw 'Coordinated member'}
    if (@($ids|Sort-Object -Unique).Count -ne $ids.Count -or (Compare-Object $ids $p.membership -CaseSensitive)) {throw 'Incomplete membership'}
    foreach($field in 'repository','remote','package'){
        Assert-DeploymentNames @($p.members|ForEach-Object {$_[$field]}) $field
    }
    # Resolve defaults separately so the original member bytes remain pinned.
    $result.ciWaitByMember=[ordered]@{}
    $retained=@($p.members | Where-Object { $_.Contains('retainRelease') } | ForEach-Object id)
    if ($retained.Count -eq $ids.Count) {throw 'No publication in this deployment.'}
    foreach ($m in $p.members) {
        Assert-DeploymentId $m.id
        $result.ciWaitByMember[$m.id]=Get-MemberCiWait $m
        Assert-DeploymentId $m.package
        Assert-DeploymentBranch $m.sourceBranch
        Assert-DeploymentBranch $m.baseBranch
        if ($m.Contains('retainRelease')) {
            $pin=$m.retainRelease
            if ($p.mode -cne 'workspace' -or $m.sourceBranch -cne $m.baseBranch -or !$m.checks.Count -or
                $pin.tag -cne ('v'+$pin.version) -or ($pin.Values -match '[\r\n]').Count -or
                @($m.dependsOn | Where-Object { $_ -cnotin $retained }).Count) {
                throw 'Retention requires a pinned stable release, unchanged dependencies and fresh workspace CI.'
            }
        }
        foreach ($path in $m.repository,$m.remote) { $null=Resolve-Input $path -Manifest }
        foreach ($field in 'tests','platforms','configurations','dependsOn') { Assert-DeploymentNames $m[$field] $field }
        Assert-DeploymentNames @($m.checks|ForEach-Object name) 'CI check'
        if (($m.checks.Count -gt 0) -ne [string]::IsNullOrWhiteSpace($m['ciExemption'])) {throw 'Declare CI or a reviewed exemption.'}
        foreach ($check in $m.checks) {
            Assert-DeploymentId $check.publisher
            if ([string]::IsNullOrWhiteSpace($check.workflow)) { throw 'Invalid CI workflow.' }
        }
    }
    $order=@()
    while ($order.Count -lt $ids.Count){
        $next=[string[]]@($p.members | Where-Object {
            $_.id -cnotin $order -and !@($_.dependsOn | Where-Object {$_ -cnotin $order}).Count
        } | ForEach-Object id)
        if (!$next.Count) {throw 'Unknown dependency or cycle'}
        [Array]::Sort($next,[StringComparer]::Ordinal)
        $order+=$next
    }
    Assert-DeploymentNames $p.consumers.id 'consumer'
    foreach ($consumer in $p.consumers) {Assert-DeploymentId $consumer.id}
    if (Compare-Object $ids @($p.consumers.products|Sort-Object -Unique) -CaseSensitive) {throw 'Incomplete consumers'}
    Assert-DeploymentNames $p.recipes.path 'recipe'
    foreach ($recipe in $p.recipes) {
        $relative=$recipe.path
        $prefix=[IO.Path]::GetFileName([IO.Path]::TrimEndingDirectorySeparator($root))+'/'
        if ($p.mode -ceq 'project' -and $p.members[0].repository -ceq $prefix.TrimEnd('/') -and
            $relative.StartsWith($prefix+'.governance/state/deployment-config/',[StringComparison]::Ordinal)) {
            $relative=$relative.Substring($prefix.Length)
        }
        if ((Get-FileHash -LiteralPath (Resolve-Input $relative -Manifest)).Hash.ToLowerInvariant() -cne $recipe.sha256) {throw 'Recipe changed'}
    }
    $result.scope=$p.scope
    $result.mode=$p.mode
    $result.order=$order
    $result.members=$p.members
    $result.consumers=$p.consumers
    $result.policyFileSha256=$document.digest
    if ($RequestPath){
        Assert-DeploymentPolicyWire $document
        $r=(Read-DeploymentDocument (Resolve-Input $RequestPath) request).value
        Assert-DeploymentId $r.id
        $key="$($r.id)-$($r.attempt)"
        if ($r.expectedGeneration -isnot [long] -or $r.attempt -isnot [long] -or
            ($r.Contains('key') -and $r.key -cne $key) -or ($DeploymentId -and $DeploymentId -cne $key) -or
            ($r.attempt -eq 1 -and $null -ne $r['supersedes']) -or
            ($r.attempt -gt 1 -and $r['supersedes'] -cne "$($r.id)-$($r.attempt-1)")) {throw 'Invalid deployment attempt.'}
        if ((Compare-Object $ids $r.sources.id -CaseSensitive) -or $result.policyFileSha256 -cne $r.policyHash) {throw 'Request must use exact canonical policy bytes'}
        foreach ($source in $r.sources) {
            $member=$p.members | Where-Object id -CEQ $source.id
            Assert-DeploymentBranch $source.topic
            if ($member.Contains('retainRelease') -and
                ($source.head -cne $source.base -or $source.version -cne $member.retainRelease.version)) {
                throw 'Retained release requires an unchanged source and the selected version.'
            }
            if ($source.head.Length -ne $source.base.Length -or $source.topic -ieq $member.baseBranch -or
                $source.version -match '[\r\n]' -or $source.head -match '[\r\n]' -or $source.base -match '[\r\n]') {throw 'Invalid candidate identity.'}
        }
        $result.request=$r
    }
    $result.status='preview-only'
}
$result|ConvertTo-Json -Depth 60
exit 0
