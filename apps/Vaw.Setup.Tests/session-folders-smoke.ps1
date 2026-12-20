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

# Claude's folder picker attaches child folders to the prompt. Classify them
# before touching the composer. These are existing folders in the test checkout.
$missing = $reader.GetMethod('Missing', [Reflection.BindingFlags]'NonPublic,Static')
$apps = [IO.Path]::GetDirectoryName($PSScriptRoot)
$workspace = [IO.Path]::GetDirectoryName($apps)
$children = [string[]]@('Vaw.Setup','Vaw.Setup.Tests','Vaw.Bridge','Vaw.Deployment' |
    ForEach-Object { [IO.Path]::Combine($apps, $_) })
$other = [IO.Path]::Combine($workspace,'docs')
$all = [string[]](@($apps) + $children)
$pending = $missing.Invoke($null, @($apps,$all,[string[]]@($apps)))
if ($pending.Length) { throw 'The picker would attach a workspace member to the prompt' }
$pending = $missing.Invoke($null, @($workspace,[string[]](@($workspace)+$children),[string[]]@($workspace)))
if ($pending.Length) { throw 'Nested repositories must be covered by the verified workspace' }
$pending = $missing.Invoke($null, @($apps,[string[]]($all + $other),[string[]]@($apps)))
if ($pending.Length -ne 1 -or $pending[0] -ne $other) { throw 'An external folder needs a separate grant' }
$pending = $missing.Invoke($null, @($children[0],$children,[string[]]@($children[0])))
if ($pending.Length -ne 3 -or $pending -notcontains $children[1]) { throw 'Sibling paths with a common prefix are independent' }
'PASS Workspace children require no picker, while external directories and sibling repositories still do'

$describe = $reader.GetMethod('Describe', [Reflection.BindingFlags]'NonPublic,Static')
$report = $describe.Invoke($null, @($apps,$all,[string[]]@($apps)))
if ($report.Warning -or $report.Summary -ne '0 additional  ·  4 inside starting folder' -or
    ($report.Details -split '\n').Count -ne 5) { throw 'Children were counted as explicit Desktop folders' }
foreach ($child in $children) {
    if (!$report.Details.Contains("Inside starting folder  ·  $child")) { throw 'Missing nested folder detail' }
}
$report = $describe.Invoke($null, @($children[0],$children,$children))
if ($report.Warning -or $report.Summary -ne '3 additional' -or
    !$report.Details.Contains("Starting folder  ·  $($children[0])")) { throw 'Starting repository counted twice' }
$report = $describe.Invoke($null, @($apps,[string[]]($all + $other),[string[]]@($apps,$children[1])))
if (!$report.Warning -or $report.Summary -ne '1 additional  ·  3 inside starting folder  ·  1 missing' -or
    !$report.Details.Contains("Missing  ·  $other")) { throw 'A missing sibling was treated as an implicit folder' }
'PASS Claude report distinguishes starting, explicit, nested and missing folders'
