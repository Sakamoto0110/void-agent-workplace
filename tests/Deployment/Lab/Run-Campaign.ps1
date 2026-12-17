[CmdletBinding()]
param([Parameter(Mandatory)][string]$LabRoot, [Parameter(Mandatory)][ValidatePattern('^[a-z0-9-]+$')][string]$Session,
      [string[]]$Cases = @('single','green') + @('A','B','C','D','E','F','G','H','J','K' | ForEach-Object {
          $group=$_; $limit=if ($group -eq 'J') {13} elseif ($group -eq 'K') {6} else {10}
          1..$limit | ForEach-Object { $group + $_.ToString('00') }
      }),[string]$Binary='Campaign')
$ErrorActionPreference='Stop'
if ($Binary -notmatch '^Campaign[a-z0-9-]*$' -or ($Cases|Where-Object {$_ -cnotmatch '^(single|green|[A-H](0[1-9]|10)|J(0[1-9]|1[0-3])|K0[1-6])$'})){throw 'Unknown campaign'}
$root=[IO.Path]::GetFullPath($LabRoot)
if ($root -ne "$HOME\VAW-Deployment-Lab" -or (Get-Item -LiteralPath $root -Force).LinkType){throw 'Bad lab root'}
$dir="$root\Recovery\campaigns\$Session"
$log="$root\Evidence\fault-injection\$Session"
foreach($p in $dir,$log){
 if([IO.Path]::Exists($p)){throw "Fresh session required: $p"}
 [void][IO.Directory]::CreateDirectory($p)
}
$runner=Join-Path $PSScriptRoot 'Containment/Invoke-LabProcess.ps1'
$before=(Get-FileHash "$root\BuildInputs\$Binary\Vaw.Deployment.dll").Hash
$stamp=[DateTime]::UtcNow
$script:errors=0
function Invoke-ScenarioGroup([string[]]$Names,[string]$Title,[switch]$Crash) {
 $result=& $runner -LabRoot $root -WorkingDirectory "$root\Recovery" -FilePath "$root\BuildInputs\dotnet\dotnet.exe" -ArgumentList (@("V:\BuildInputs\$Binary\Campaign.dll",$Session)+$Names) -PassThru -TimeoutSeconds 1200
 $result|ConvertTo-Json -Depth 12|Out-File "$log\$Title.json" -NoClobber -Encoding utf8
 if($result.TimedOut -or (!$Crash -and $result.ExitCode -ne 0) -or ($Crash -and ($result.ExitCode -eq 0 -or $result.StdErr))){$script:errors++;$result.StdErr.Substring(0,[Math]::Min($result.StdErr.Length,650))}
 "$Title $($result.ExitCode) $([DateTime]::UtcNow.ToString('T'))"
}
foreach($case in $Cases|Where-Object {$_ -cmatch '^E0[1-8]$'}){
 Invoke-ScenarioGroup @("$case+crash") "$case-crash" -Crash
 if(!(Test-Path -LiteralPath "$dir\$case\interrupted")){throw "$case did not reach its checkpoint"}
 Invoke-ScenarioGroup @("$case+restart") "$case-restart"
}
if($Cases -contains 'G08'){
 $sentinel="$log\denied";[void][IO.Directory]::CreateDirectory($sentinel)
 [IO.File]::WriteAllText("$sentinel\outside.txt",'Do not write')
 [void][IO.Directory]::CreateDirectory("$dir\G08")
 $null=New-Item -ItemType Junction -Path "$dir\G08\escape" -Target $sentinel
}
if($Cases -contains 'G09'){
 $temp="$dir\G09\.local"
 [void][IO.Directory]::CreateDirectory($temp)
 [IO.File]::WriteAllText("$temp\test.tmp",'discard')
 Invoke-ScenarioGroup @('G09+suspend') 'G09-suspend'
 if((Get-Item -LiteralPath $temp -Force).LinkType -or (Resolve-Path -LiteralPath $temp).Path -ne $temp){throw 'Scratch redirected'}
 [IO.File]::Delete("$temp\test.tmp")
 [IO.Directory]::Delete($temp,$false)
 Invoke-ScenarioGroup @('G09+restart') 'G09-restart'
}
foreach($group in ($Cases|Where-Object {$_ -cnotmatch '^E0[1-8]$|^G09$'}|Group-Object {$_.Substring(0,1)})){
 Invoke-ScenarioGroup $group.Group $group.Name
}
if($Cases -contains 'G08'){
 $link=Get-Item -LiteralPath "$dir\G08\escape" -Force
 if ($link.LinkType -ne 'Junction' -or $link.Target -ne $sentinel -or (Get-Content "$sentinel\outside.txt" -Raw) -cne 'Do not write'){throw 'Boundary test changed'}
 [IO.Directory]::Delete($link.FullName,$false)
}
$missed=@(foreach($case in $Cases){
 $suffix=if($case -match '^E0[1-8]$|^G09$'){'restart'}else{$case}
 $receipt="$dir\$case\result-$suffix.json"
 if(!(Test-Path -LiteralPath $receipt) -or !(Get-Content -LiteralPath $receipt -Raw|ConvertFrom-Json).passed){$case}
})
if ((Get-FileHash "$root\BuildInputs\$Binary\Vaw.Deployment.dll").Hash -ne $before){throw 'Mixed binaries in campaign'}
$run=[ordered]@{session=$Session;binary=$before;tests=(Get-FileHash "$root\BuildInputs\$Binary\Campaign.dll").Hash;from=$stamp;to=[DateTime]::UtcNow;cases=$Cases;errors=$script:errors;missing=$missed;scope='Instrumented coordinator, simulated Git and hosted effects, isolated processes, real journal and evidence files'}
$run|ConvertTo-Json -Depth 8|Out-File "$log\summary.json" -Encoding utf8 -NoClobber
if($missed.Count -or $script:errors){throw "Inspect campaign $Session. Missing $missed"}
