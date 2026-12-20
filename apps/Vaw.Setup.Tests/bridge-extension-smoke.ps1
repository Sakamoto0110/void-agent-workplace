# Check the exported Desktop bundle and run its real Claude server in an isolated profile.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath, [Parameter(Mandatory)][string]$BridgeExecutable,
      [Parameter(Mandatory)][string]$Scratch)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$assembly = [Reflection.Assembly]::LoadFrom((Get-Item -LiteralPath $AssemblyPath).FullName)
$flags = [Reflection.BindingFlags]'NonPublic,Static'
$export = $assembly.GetType('Vaw.Setup.BridgeExtension', $true).GetMethod('Export', $flags)
$query = $assembly.GetType('Vaw.Setup.McpStdio', $true).GetMethod('QueryAsync', $flags)
if (![IO.Path]::IsPathFullyQualified($Scratch) -or (Test-Path -LiteralPath $Scratch)) { throw 'Use a new absolute scratch path.' }
$runtime = [IO.Directory]::CreateDirectory("$Scratch/VAW runtime").FullName
$folder = [IO.Directory]::CreateDirectory("$Scratch/bridge").FullName
$copy = Join-Path $folder 'Vaw.Bridge.exe'
$destination = Join-Path $Scratch 'vaw-bridge.mcpb'
Copy-Item -LiteralPath $BridgeExecutable -Destination $copy
Set-Content -LiteralPath "$folder/private.txt" -Value 'Not part of this extension.'
Set-Content -LiteralPath "$runtime/vaw.ps1" -Value '# Empty runtime for discovery only.'
$arguments = [object[]]@([string]$copy, [string]$runtime, [string]$destination)
$export.Invoke($null, $arguments)
$archive = [IO.Compression.ZipFile]::OpenRead($destination)
try {
    if ($archive.Entries.Count -ne 2 -or
        (Compare-Object @('manifest.json','server/Vaw.Bridge.exe') @($archive.Entries.FullName))) {
        throw 'Unexpected bundle content.'
    }
} finally { $archive.Dispose() }
$extension = Join-Path $Scratch 'extension'
[IO.Compression.ZipFile]::ExtractToDirectory($destination, $extension)
$manifest = Get-Content -LiteralPath "$extension/manifest.json" -Raw | ConvertFrom-Json
$entry = Join-Path $extension $manifest.server.entry_point
$command = $manifest.server.mcp_config
if ($manifest.name -cne 'vaw-bridge' -or $command.command -cne '${__dirname}/server/Vaw.Bridge.exe' -or
    $command.args.Count -ne 2 -or $command.args[0] -cne 'claude' -or $command.args[1] -cne $runtime -or
    (Get-FileHash -LiteralPath $entry).Hash -cne (Get-FileHash -LiteralPath $BridgeExecutable).Hash -or
    (& $entry --version) -cne "VAW Bridge $($manifest.version)") { throw 'Incorrect Desktop server identity.' }
$initial = [Text.Json.Nodes.JsonNode]::Parse('{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"VAW extension test","version":"1"}}')
$request = [object[]]@([string]$entry, [string[]]$command.args, $initial.PSObject.BaseObject, 'notifications/initialized', 'tools/list', [Text.Json.Nodes.JsonObject]::new())
$tools = $query.Invoke($null, $request).GetAwaiter().GetResult().ToJsonString() | ConvertFrom-Json -AsHashtable
if ((Compare-Object @('bridge_connect','bridge_wait','bridge_ask','bridge_reply','bridge_leave') $tools.tools.name) -or
    (Test-Path -LiteralPath "$runtime/mcp/bridge.sqlite")) { throw 'Unexpected tool discovery or traffic.' }
$prior = (Get-FileHash -LiteralPath $destination).Hash
Set-Content -LiteralPath "$folder/Vaw.Bridge.dll" -Value 'Development output'
$blocked = $false
try { $export.Invoke($null, $arguments) } catch { $blocked = $true }
if (!$blocked -or $prior -cne (Get-FileHash -LiteralPath $destination).Hash) { throw 'A partial export replaced a valid bundle.' }
"PASS $($manifest.version) Desktop bundle, packaged executable, handshake, five tools and failed export preservation"
