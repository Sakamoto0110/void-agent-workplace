[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LabRoot,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9-]{0,12}$')][string]$Attempt,
    [Parameter(Mandatory)]
    [ValidateSet('Prepare','Stable','ArchiveA','Configure','WarmTests','Engine','EnginePreflight','DebugPreflight','FinishEngine',
                 'ImportEngine','StageSdk','Consumer','ConsumerUnit','Lib','Inspector','EditorPreflight','BoundaryPreflight',
                 'Editor','HiddenScene','Audit','Verify','ProbeA','ProbeB','Integrated','All')]
    [string]$Stage,
    [ValidateRange(1,24)][int]$Jobs = 6,
    [ValidatePattern('^[a-z][a-z0-9-]{0,12}$')][string]$EngineAttempt,
    [ValidatePattern('^[a-z][a-z0-9-]{0,30}$')][string]$IntegratedBranch,
    [ValidateRange(1,86400)][int]$TimeoutSeconds = 3600
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$runner=Join-Path $PSScriptRoot '../Containment/Invoke-LabProcess.ps1'
. (Join-Path $PSScriptRoot '../Containment/Common.ps1')
$lab=Get-LabRoot $LabRoot
$recipe=Get-LabChild $lab "$lab\BuildInputs\PixieRecipe"
$log=Get-PlainLabPath "$lab\Evidence\pixie"
foreach ($file in 'qualify.py','Probe.cs') {
    $staged=Get-LabChild $lab "$recipe\$file"
    $hash=(Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $file)).Hash
    if ((Get-FileHash -LiteralPath $staged).Hash -cne $hash) {throw "Staged recipe differs at $file"}
}
$stamp=[DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffffffZ')
$args0=@('-I','-B','-u',"$recipe\qualify.py",$lab,$Attempt,$Stage,[string]$Jobs)
if ($Stage -in 'ImportEngine','StageSdk','BoundaryPreflight','Integrated') {
    if (!$EngineAttempt -or $EngineAttempt -eq $Attempt) { throw 'Provide a distinct EngineAttempt.' }
    $args0 += $EngineAttempt
}
if ($Stage -eq 'Integrated') {
    if (!$IntegratedBranch) { throw 'Provide the base branch suffix.' }
    $args0 += $IntegratedBranch
}
$begin=[DateTime]::UtcNow
$scriptHash=(Get-FileHash -LiteralPath "$recipe\qualify.py").Hash
$probeHash=(Get-FileHash -LiteralPath "$recipe\Probe.cs").Hash
$result=& $runner -LabRoot $lab -WorkingDirectory $recipe -FilePath "$lab\BuildInputs\python\python.exe" -ArgumentList $args0 -TimeoutSeconds $TimeoutSeconds -PassThru
$receipt=[ordered]@{
    stage=$Stage;attempt=$Attempt;startedUtc=$begin;endedUtc=[DateTime]::UtcNow
    scriptSha256=$scriptHash
    probeSha256=$probeHash
    exitCode=$result.ExitCode;timedOut=$result.TimedOut;stdout=$result.StdOut;stderr=$result.StdErr
}
$receipt |ConvertTo-Json -Depth 8|Out-File -LiteralPath "$log\$stamp-$Attempt-$Stage.json" -NoClobber -Encoding utf8
if ($result.TimedOut -or $result.ExitCode -ne 0) {
    [Console]::Error.Write($result.StdErr)
    throw "Lab qualification stage $Stage failed. See $stamp-$Attempt-$Stage.json"
}
$result.StdOut
