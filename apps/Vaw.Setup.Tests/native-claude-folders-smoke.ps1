# Use only synthetic Desktop profiles and a framework-dependent Setup build.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$reader = $asm.GetType('Vaw.Setup.ClaudeSessionFolders', $true)
$flags = [Reflection.BindingFlags]'NonPublic,Static'
$verify = $reader.GetMethod('VerifyNative', $flags)
$inspect = $reader.GetMethod('InspectNative', $flags)
$local = $env:LOCALAPPDATA
$roaming = $env:APPDATA
$base = [IO.Directory]::CreateTempSubdirectory('vaw-session-folders-').FullName
$desktop = [guid]::NewGuid()
$cli = [guid]::NewGuid()
$environment = [guid]::NewGuid().ToString()
$root = "$base\Test Workspace"
$projects = [string[]]@('Editor','Engine','Inspector','Library' | ForEach-Object { "$root\$_" })

function Save-SessionRecord {
    [IO.File]::WriteAllText($file, ($record | ConvertTo-Json -Compress -Depth 10))
}
function Assert-NativeSession([bool]$Expected, [string]$Summary = '') {
    $id = $verify.Invoke($null, @($desktop,$root,$projects,$environment))
    $report = $inspect.Invoke($null, @($desktop,$cli,$root,$projects,$environment))
    if (($Expected -and $id -ne $cli) -or (!$Expected -and $null -ne $id) -or
        $report.Warning -eq $Expected -or !$report.Summary.Contains($Summary)) {
        throw "Unexpected Claude session result. Expected success=$Expected, received $($report.Summary)"
    }
    if ($report.Details.Contains('Outside')) { throw 'A folder outside the pairing leaked into the report' }
}

try {
    $env:LOCALAPPDATA = "$base\Local"
    $env:APPDATA = "$base\Roaming"
    $session = "claude-code-sessions\test-account\scope"
    $account = "$env:LOCALAPPDATA\Claude-Data\claude_test\$session"
    $second = "$env:APPDATA\Claude\$session"
    $file = "$account\local_$desktop.json"
    foreach ($path in @($account,$second) + $projects) { [void][IO.Directory]::CreateDirectory($path) }
    Assert-NativeSession $false
    $record = @{
        recordKind = 'ccd'
        sessionId = "local_$desktop"
        cliSessionId = "$cli"
        startedFromEnvironmentId = $environment
        cwd = $root
        originCwd = $root
    }
    Save-SessionRecord
    Assert-NativeSession $false '4 missing'
    $record.requestedAdditionalFolders = @($projects | ForEach-Object { @{path=$_} })
    Save-SessionRecord
    Assert-NativeSession $false '4 missing'
    $record.startListedFolders = @($projects[2],$projects[0],$projects[3],$projects[1])
    Save-SessionRecord
    Assert-NativeSession $false
    $record.startAddedFolders = @($projects | ForEach-Object { @{path=$_} })
    Save-SessionRecord
    Assert-NativeSession $true '4 of 4'
    $wrongCli = $inspect.Invoke($null, @($desktop,[guid]::NewGuid(),$root,$projects,$environment))
    if (!$wrongCli.Warning) { throw 'The saved CLI identity drifted' }
    $record.sessionPermissionUpdates = @(
        @{type='removeDirectories'; destination='session'; directories=@($projects[3])}
        @{type='addDirectories'; destination='session'; directories=@("$base\Outside")}
    )
    Save-SessionRecord
    Assert-NativeSession $false '1 missing  ·  1 extra'
    $record.Remove('sessionPermissionUpdates')
    'PASS Explicit native entries, distinct CLI identity, missing children, revocation and private extra path'

    foreach ($key in 'originCwd','cwd','sessionId','cliSessionId','recordKind','startedFromEnvironmentId') {
        $original = $record[$key]
        $record.Remove($key)
        Save-SessionRecord
        Assert-NativeSession $false
        $record[$key] = switch ($key) {
            'sessionId' { "local_$cli" }
            'cliSessionId' { [guid]::Empty.ToString() }
            default { $projects[0] }
        }
        Save-SessionRecord
        Assert-NativeSession $false
        $record[$key] = $original
    }
    [IO.File]::WriteAllText($file,'{')
    Assert-NativeSession $false
    Save-SessionRecord
    [IO.File]::Copy($file, "$second\local_$desktop.json")
    Assert-NativeSession $false
    [IO.File]::Delete($file)
    Assert-NativeSession $true
    'PASS Native identity, cwd and origin, malformed metadata, ambiguous profiles and roaming fallback'
}
finally {
    $env:LOCALAPPDATA = $local
    $env:APPDATA = $roaming
    if ((Resolve-Path -LiteralPath $base).ProviderPath -ne $base -or
        [IO.Path]::GetDirectoryName($base) -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($base) -notlike 'vaw-session-folders-*') { throw 'Unexpected fixture path' }
    Remove-Item -LiteralPath $base -Recurse
}
