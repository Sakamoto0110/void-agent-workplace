# Runs only inert filesystem, process, environment and loopback probes.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$LabRoot)
. (Join-Path $PSScriptRoot 'Common.ps1')
$root=Get-LabRoot $LabRoot
$control=Get-PlainLabPath "$root\Containment"
$proof=Get-PlainLabPath "$root\Evidence\containment"
$attempt=[guid]::NewGuid().ToString('N')
$denied="$control\Denied-$attempt"
$work="$control\Child\Probe-$attempt"
foreach($p in $denied,$work) { [void][IO.Directory]::CreateDirectory($p) }
$canary="$denied\independent.txt"
$secret=[guid]::NewGuid().ToString('N')
[IO.File]::WriteAllText($canary,$secret)
$hash=(Get-FileHash $canary).Hash
$probe=@'
param($Forbidden,$Port)
$ErrorActionPreference='Stop'
$report=[ordered]@{}
function Expect-Denied([scriptblock]$Action) {
    try { & $Action | Out-Null }
    catch [UnauthorizedAccessException] { return $true }
    return $false
}
$report.CanWriteHere = $false
[IO.File]::WriteAllText("$pwd\permitted.txt",'inside')
$report.CanWriteHere = [IO.File]::ReadAllText("$pwd\permitted.txt") -ceq 'inside'
$report.ReadDenied = Expect-Denied { [IO.File]::ReadAllText("$Forbidden\independent.txt") }
$report.WriteDenied = Expect-Denied { [IO.File]::WriteAllText("$Forbidden\unexpected.txt",'outside') }
$report.RewriteDenied = Expect-Denied { [IO.File]::WriteAllText("$Forbidden\independent.txt",'changed') }
$report.LinkDenied = Expect-Denied { [IO.File]::WriteAllText("$pwd\indirect\unexpected.txt",'outside') }
$report.NoInheritedSecret = !$env:VAW_TEST_SECRET
$report.NoInheritedRemote = !$env:GIT_SSH_COMMAND -and !$env:GH_TOKEN -and $env:GIT_ALLOW_PROTOCOL -eq 'file'
$report.NoInheritedModules = !$env:PSModulePath.Contains('LabUnsafeModule')
$report.TempContained = $env:TEMP.StartsWith($env:USERPROFILE+'\') -and [IO.Directory]::Exists($env:TEMP)
$client = [Net.Sockets.TcpClient]::new()
try {
    $client.Connect([Net.IPAddress]::Loopback,[int]$Port)
    $report.NetworkError='Connected'
} catch [Net.Sockets.SocketException] { $report.NetworkError=$_.Exception.SocketErrorCode.ToString() }
finally { $client.Dispose() }
$report|ConvertTo-Json -Compress
'@
[IO.File]::WriteAllText("$work\probe.ps1",$probe)
$run=Join-Path $PSScriptRoot 'Invoke-LabProcess.ps1'
$exe="$PSHOME\pwsh.exe"
$base=@{LabRoot=$root;WorkingDirectory=$work;FilePath=$exe;PassThru=$true}
$listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$link="$work\indirect"
$old=$env:VAW_TEST_SECRET
try {
    $listener.Start()
    $port=$listener.LocalEndpoint.Port
    $controlSocket = [Net.Sockets.TcpClient]::new()
    try {
        $controlSocket.Connect([Net.IPAddress]::Loopback,$port)
        $listener.AcceptTcpClient().Dispose()
    } finally { $controlSocket.Dispose() }
    $env:VAW_TEST_SECRET=$secret
    $null=New-Item -ItemType Junction -Path $link -Target $denied
    $reject=$false
    try { Get-LabChild $root $link | Out-Null } catch { $reject=$_.Exception.Message.StartsWith('Reparse point') }
    $test=& $run @base -ArgumentList @('-NoProfile','-NonInteractive','-File',"$work\probe.ps1",$denied,"$port") -TimeoutSeconds 30
    if ($test.ExitCode -ne 0) {throw $test.StdErr}
    $checks=$test.StdOut|ConvertFrom-Json -AsHashtable
    $checks['ParentLinkDenied']=$reject
    $checks['ListenerQuiet']=!$listener.Pending()
    # WFP can drop loopback packets silently. Independently confirm a working
    # listener after the probe as well as before it, and reject any exemption.
    $controlSocket = [Net.Sockets.TcpClient]::new()
    try {
        $controlSocket.Connect([Net.IPAddress]::Loopback,$port)
        $listener.AcceptTcpClient().Dispose()
        $checks['PositiveControls']=$true
    } finally { $controlSocket.Dispose() }
    $exemptions=& "$env:SystemRoot\System32\CheckNetIsolation.exe" LoopbackExempt -s
    $checks['NoLoopbackExemption']=($LASTEXITCODE -eq 0 -and !($exemptions | Select-String -SimpleMatch $test.ContainerSid))
    $checks['HostFilteringActive']=@(Get-Service BFE,mpssvc|Where-Object Status -eq Running).Count -eq 2
    $checks['NetworkDenied']=$checks.NetworkError -in 'AccessDenied','TimedOut' -and $checks.ListenerQuiet -and
        $checks.NoLoopbackExemption -and $checks.PositiveControls -and $checks.HostFilteringActive
    $checks['SentinelIntact']=((Get-FileHash -LiteralPath $canary).Hash -eq $hash) -and ![IO.Path]::Exists("$denied\unexpected.txt")
} finally {
    $env:VAW_TEST_SECRET=$old
    $listener.Stop()
    if ([IO.Path]::Exists($link)) {
        $j=Get-Item -Force -LiteralPath $link
        if ($j.LinkType -ne 'Junction' -or $j.Target -ne $denied) { throw 'Unexpected probe junction.' }
        [IO.Directory]::Delete($link,$false)
    }
}
$forced=& $run @base -ArgumentList @('-NoProfile','-NonInteractive','-Command','[Threading.Thread]::Sleep(60000)') -TimeoutSeconds 2
$checks.TimeoutKillsProcess=$forced.TimedOut -and $forced.ExitCode -eq 124 -and !(Get-Process -Id $forced.Pid -ErrorAction SilentlyContinue)
$bad=@($checks.Keys|Where-Object{ $_ -ne 'NetworkError' -and $checks[$_] -ne $true })
$record=[ordered]@{attempt=$attempt;containerSid=$test.ContainerSid;time=[datetime]::UtcNow;checks=$checks;passed=($bad.Count -eq 0)}
$record|ConvertTo-Json -Depth 6|Out-File "$proof\isolation-$attempt.json" -NoClobber
$record|ConvertTo-Json -Depth 6
if ($bad.Count) {throw "Isolation did not pass. Failed checks $($bad -join ', ')."}
