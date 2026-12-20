# Exercise native session records without using an account or opening either client.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$reader = $asm.GetType('Vaw.Setup.ClaudeSessionFolders', $true)
$parse = $reader.GetMethod('Parse', [Reflection.BindingFlags]'NonPublic,Static')
$session = [guid]::NewGuid()
$root = 'C:\Test Work\CLI'
$other = 'C:\Test Work\Engine'
$third = 'C:\Test Work\Studio'
$fourth = 'C:\Test Work\Inspector'
$record = @{
    recordKind = 'ccd'
    sessionId = "local_$session"
    cliSessionId = "$session"
    cwd = $root
    originCwd = $root
}
function Read-TestFolders {
    $document = [Text.Json.JsonDocument]::Parse(($record | ConvertTo-Json -Compress -Depth 10))
    try { $parse.Invoke($null, @($document.RootElement,$session,$root)) }
    finally { $document.Dispose() }
}
function Assert-TestFolders([string[]]$Expected) {
    $actual = @(Read-TestFolders)
    if ($actual[0] -ne $root -or (Compare-Object $Expected $actual)) { throw 'Unexpected session folders' }
}
function Assert-InvalidRecord {
    try { $null = Read-TestFolders }
    catch [System.Management.Automation.MethodInvocationException] { return }
    throw 'An invalid session was accepted'
}
Assert-TestFolders @($root)
$record.startAddedFolders = @(@{path=$other})
$record.requestedAdditionalFolders = @(@{path=$other})
$record.startListedFolders = @($other)
$add = @{type='addDirectories'; destination='session'; directories=@($third,$fourth); realPaths=@{$third=$third; $fourth=$fourth}}
$remove = @{type='removeDirectories'; destination='session'; directories=@($third)}
$record.sessionPermissionUpdates = @($add,$remove)
Assert-TestFolders @($root,$other,$fourth)
$record.sessionPermissionUpdates += $add
Assert-TestFolders @($root,$other,$third,$fourth)
$add.realPaths[$third] = $other
Assert-InvalidRecord
$add.realPaths[$third] = $third
$record.originCwd = $other
Assert-InvalidRecord
$record.originCwd = $root
$record.startListedFolders = @('..\Extra')
Assert-InvalidRecord
$record.startListedFolders = @()
$record.cliSessionId = [guid]::NewGuid().ToString()
Assert-InvalidRecord
'PASS Desktop session roots, duplicate entries, additions, removals, path drift and identity checks'
