# Source only. Use after the owner has approved this exact reviewed digest.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepositoryPath,
    [Parameter(Mandatory)][string]$PolicyPath,
    [Parameter(Mandatory)][string]$RequestPath,
    [Parameter(Mandatory)][ValidateSet('run','resume','retry','abort','rollback','supersede')][string]$Operation,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{64}$')][string]$PlanSha256,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ApprovalReference,
    [ValidateRange(1,24)][int]$ValidHours=12
)
$ErrorActionPreference='Stop'
function Write-VawDeploymentDecision([string]$Root,$Plan,[string]$Digest,[string]$Reference,[int]$Hours) {
    $directory=$Root
    foreach ($component in 'registry','deployment-host','approvals',$Plan.scope) {
        $directory=[IO.Path]::Combine($directory,$component)
        if (![IO.Directory]::Exists($directory)) { [void][IO.Directory]::CreateDirectory($directory) }
        if ([IO.File]::GetAttributes($directory) -band [IO.FileAttributes]::ReparsePoint) {throw 'Linked decision store.'}
    }
    $path=Join-Path $directory "$Digest.json"
    $now=[DateTimeOffset]::UtcNow
    $record=[ordered]@{plan=$Plan;reference=$Reference;issuedAt=$now.ToString('O')
        expiresAt=$now.AddHours($Hours).ToString('O');nonce=[guid]::NewGuid().ToString('D')}
    $temp=Join-Path $directory "$($record.nonce).pending"
    $bytes=[Text.Encoding]::UTF8.GetBytes(($record|ConvertTo-Json -Compress -Depth 8))
    $file=[IO.File]::Open($temp,'CreateNew','Write','None')
    try { $file.Write($bytes,0,$bytes.Length); $file.Flush($true) } finally { $file.Dispose() }
    [IO.File]::Move($temp,$path,$true)
    [ordered]@{status='approved';planSha256=$Digest;decision=$path;expiresAt=$record.expiresAt}|ConvertTo-Json
}
$source=Split-Path -Parent $PSScriptRoot
$arguments=@{RepositoryPath=$RepositoryPath;PolicyPath=$PolicyPath;RequestPath=$RequestPath;Operation=$Operation}
$review=& "$source/vaw.ps1" deployment prepare @arguments |ConvertFrom-Json -AsHashtable -Depth 80 -DateKind String
if ($LASTEXITCODE -or $review.status -cne 'review_required' -or $review.planSha256 -cne $PlanSha256 -or
    $review.plan.scope -cnotmatch '\A[a-z0-9][a-z0-9_-]{0,63}\z' -or $review.plan.operation -cne $Operation -or
    [string]::IsNullOrWhiteSpace($ApprovalReference) -or $ApprovalReference.Length -gt 160 -or
    $ApprovalReference -match '[\x00-\x1f\x7f]') { throw 'Review the exact plan again before approving.' }
Write-VawDeploymentDecision -Root $source -Plan $review.plan -Digest $PlanSha256 -Reference $ApprovalReference -Hours $ValidHours
