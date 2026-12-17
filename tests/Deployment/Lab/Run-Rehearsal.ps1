[CmdletBinding()]
param([Parameter(Mandatory)][string]$LabRoot,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9-]{0,30}$')][string]$Session,
    [Parameter(Mandatory)][ValidateSet('solo','pixie')][string]$Mode,
    [Parameter(Mandatory)][ValidatePattern('^Campaign[a-z0-9-]*$')][string]$Binary,
    [Parameter(Mandatory)][string[]]$Actions)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Containment/Common.ps1')
$root=Get-LabRoot $LabRoot
$dir=Get-PlainLabPath "$root\Evidence"
foreach ($part in 'deployment-history',$Session) {
    $dir=Join-Path $dir $part
    if (![IO.Path]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    $dir=Get-PlainLabPath $dir
}
$project=if($Mode -eq 'solo'){'StandaloneProject'}else{'PixieEngineWorkspace'}
$path="$root\$project\.governance\state\rehearsal\$Session"
$runner=Join-Path $PSScriptRoot 'Containment/Invoke-LabProcess.ps1'
foreach ($task in $Actions){
    if ($task -cnotmatch '^(run|resume|rollback)(?: ([a-z0-9/-]+))?$'){throw "Invalid command $task"}
    $action=$Matches[1]
    $point=if ($Matches.Contains(2)){$Matches[2]}else{'-'}
    $stamp=[DateTime]::UtcNow
    $file=$stamp.ToString('yyyyMMddTHHmmssfffffffZ')+'-'+$action
    $log=[ordered]@{session=$Session;mode=$Mode;task=$task;start=$stamp;library=(Get-FileHash "$root\BuildInputs\$Binary\Vaw.Deployment.dll").Hash
        campaign=(Get-FileHash "$root\BuildInputs\$Binary\Campaign.dll").Hash}
    $run=& $runner -LabRoot $root -WorkingDirectory "$root\Recovery" -FilePath "$root\BuildInputs\dotnet\dotnet.exe" -ArgumentList @(
        "V:\BuildInputs\$Binary\Campaign.dll",'physical',$Session,$Mode,$action,$point) -PassThru -TimeoutSeconds 2400
    $log.end=[DateTime]::UtcNow
    $log.result=$run
    $log|ConvertTo-Json -Depth 20|Out-File -FilePath "$dir\$file.json" -Encoding utf8 -NoClobber
    $run.StdOut
    if ($point -ne '-'){
        $hash=[Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('"'+$point+'"')))
        $pin=Get-PlainLabPath "$path\interruptions\$hash.json"
        if ($run.ExitCode -eq 0 -or $run.TimedOut -or $run.StdErr -or !(Test-Path $pin) -or
            (Get-Content -LiteralPath $pin -Raw|ConvertFrom-Json).label -cne $point){throw "Interruption not confirmed at $point. $($run.StdErr)"}
        "Interruption confirmed at $point"
    } elseif ($run.ExitCode -ne 0 -or $run.TimedOut) {throw "Execution failed. $($run.StdErr)"}
}
