# Exercise cancellation during turn/start, using a local CLI double only.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$type = $asm.GetType('Vaw.Setup.CodexPairedChat', $true)
$flags = [Reflection.BindingFlags]'NonPublic,Static'
$create = $type.GetMethod('CreateAsync', $flags)
$delete = $type.GetMethod('DeleteCanceledAsync', $flags)
$release = $type.GetMethod('Release', $flags)
$base = [IO.Directory]::CreateTempSubdirectory('vaw-codex-cancel-').FullName
$root = "$base\Test Workspace"
$project = "$root\Editor"
$exe = "$base\bin\double.exe"

function Test-Cleanup([guid]$Thread, [string]$Directory = $root, [string]$Client = $exe) {
    $delete.Invoke($null, @($Client,$Directory,$Thread)).GetAwaiter().GetResult()
}

try {
    [void][IO.Directory]::CreateDirectory($project)
    [IO.File]::WriteAllText("$base\double.csproj", @'
<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net10.0</TargetFramework>
<ImplicitUsings>enable</ImplicitUsings><OutputType>Exe</OutputType></PropertyGroup></Project>
'@)
    [IO.File]::WriteAllText("$base\NuGet.Config", '<configuration><packageSources><clear/></packageSources></configuration>')
    [IO.File]::WriteAllText("$base\Program.cs", @'
using System.Text.Json;
using System.Text.Json.Nodes;
var mode = File.ReadAllText("mode");
if (args[0] == "delete")
{
    File.AppendAllLines("calls", [string.Join(" ", args)]);
    return mode == "denied" ? 1 : 0;
}
if (args[0] != "app-server") return 2;
while (Console.ReadLine() is string line)
{
    var request = JsonNode.Parse(line)!;
    var id = request["id"]?.GetValue<int>();
    object result = new {};
    switch ((string)request["method"]!)
    {
        case "initialize": break;
        case "initialized": continue;
        case "project/list": result = new { data = Array.Empty<string>(), nextCursor = (string)null }; break;
        case "thread/start":
            var cwd = Environment.CurrentDirectory;
            var runtimeWorkspaceRoots = new[] { Path.Combine(cwd, "Editor") };
            var env = new { environmentId = "local", cwd, runtimeWorkspaceRoots };
            var turns = mode == "existing" ? new[] { "previous turn" } : Array.Empty<string>();
            var thread = new { id = File.ReadAllText("id"), cwd, ephemeral = false, turns, environments = new[] { env } };
            result = new { thread, cwd, runtimeWorkspaceRoots, sandbox = new { type = "readOnly", networkAccess = mode == "mismatch" } };
            break;
        case "turn/start":
            File.WriteAllText("turn", "started");
            Thread.Sleep(TimeSpan.FromSeconds(30));
            return 3;
        default: return 4;
    }
    Console.WriteLine(JsonSerializer.Serialize(new { id, result }));
}
return 0;
'@)
    dotnet build "$base\double.csproj" -o "$base\bin" --nologo -v:q -p:NuGetAudit=false -p:UseSharedCompilation=false
    foreach ($mode in 'existing','mismatch','release','denied','cancel') {
        $id = [guid]::NewGuid()
        [IO.File]::WriteAllText("$root\id", "$id")
        [IO.File]::WriteAllText("$root\mode", $mode)
        [IO.File]::Delete("$root\turn")
        [IO.File]::Delete("$root\calls")
        $received = [Collections.Concurrent.ConcurrentQueue[guid]]::new()
        $action = [Action[guid]]$received.Enqueue
        $stop = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(10))
        try {
            $task = $create.Invoke($null, @($exe,$project,[string[]]@($project),$root,'Scratch','test',$stop.Token,$root,$action))
            while (!$task.IsCompleted -and ![IO.File]::Exists("$root\turn")) { Start-Sleep -Milliseconds 25 }
            if ($mode -in 'existing','mismatch') {
                if (!$task.IsFaulted -or !$received.IsEmpty -or [IO.File]::Exists("$root\turn")) {
                    throw "Accepted invalid thread/start response in $mode"
                }
                $stop.Cancel()
                if (Test-Cleanup $id) { throw 'An invalid receipt authorized cleanup' }
                continue
            }
            if ($task.IsCompleted -or $received.Count -ne 1 -or $received.ToArray()[0] -ne $id) {
                throw "New thread UUID not delivered before cancellation in $mode"
            }
            if (Test-Cleanup $id) { throw 'An active attempt authorized cleanup' }
            if ($mode -eq 'release') { $release.Invoke($null, @($id)) }
            $stop.Cancel()
            try { [void]$task.GetAwaiter().GetResult() }
            catch { if (!$task.IsCanceled) { throw } }
            if (!$task.IsCanceled) { throw 'The turn continued after cancellation' }
            if ((Test-Cleanup ([guid]::NewGuid())) -or (Test-Cleanup $id $project) -or
                (Test-Cleanup $id $root "$base\other.exe") -or [IO.File]::Exists("$root\calls")) {
                throw 'Accepted an unrelated client, directory or thread'
            }
            if ((Test-Cleanup $id) -ne ($mode -eq 'cancel')) { throw "Incorrect cleanup outcome in $mode" }
            if (Test-Cleanup $id) { throw 'Repeated deletion authorized' }
            if ($mode -eq 'release') {
                if ([IO.File]::Exists("$root\calls")) { throw 'A released thread was deleted' }
            } elseif ([IO.File]::ReadAllText("$root\calls").Trim() -cne "delete --force $id") {
                throw "Expected exactly one UUID-specific deletion in $mode"
            }
        } finally {
            $stop.Cancel()
            $stop.Dispose()
            $release.Invoke($null, @($id))
        }
    }
    'PASS Fresh thread validation, pending turn interruption, UUID-only cleanup, release and CLI refusal'
}
finally {
    if ((Resolve-Path -LiteralPath $base).ProviderPath -ne $base -or
        [IO.Path]::GetDirectoryName($base) -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($base) -notlike 'vaw-codex-cancel-*') { throw 'Unexpected fixture path' }
    Remove-Item -LiteralPath $base -Recurse
}
