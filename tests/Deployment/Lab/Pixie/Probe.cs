// Run in a fresh isolated process against the installed public editor bits.
// This probe is deliberately separate from visual startup and tests the actual managed
// binding and native loader without requiring a desktop, a graphics driver or saved settings.
using System.Reflection;
using System.Runtime.Loader;
using System.Security.Cryptography;
using System.Text.Json;

if (args.Length is not (6 or 8) || args[5] is not ("A" or "B")) return 2;
var editorRoot = Path.GetFullPath(args[0]);
var sdkRoot = Path.GetFullPath(args[1]);
var hashes = new Dictionary<string, string>();
var ctx = AssemblyLoadContext.Default;
foreach (string name in new[] { "PixieLib", "PixieInspector", "PixieInspector.ImGui", "PixieEditor" })
{
    string file = Path.Combine(editorRoot, name + ".dll");
    var loaded = ctx.LoadFromAssemblyPath(file);
    if (!file.Equals(loaded.Location, StringComparison.OrdinalIgnoreCase) || loaded.GetName().Name != name)
        throw new InvalidOperationException("Unexpected assembly provenance in " + loaded.Location);
    hashes[name] = Hash(loaded.Location);
}
var editor = ctx.LoadFromAssemblyName(new AssemblyName("PixieEditor"));
var testEntry = editor.GetType("DeploymentFixture.EditorContract");
if ((args[5] == "B") != (testEntry is not null)) return 3;
string? contract = null;
try
{
    contract = (string?)testEntry?.GetMethod("Read")!.Invoke(null, null);
    if (args[5] == "B" && contract != "Editor/2:Inspector/2:Lib/2") return 4;
}
catch (TargetInvocationException error)
    when (error.GetBaseException() is TypeLoadException or MissingMethodException or FileLoadException or FileNotFoundException)
{
    Console.WriteLine(JsonSerializer.Serialize(new {
        rejected = "incompatible-managed-contract", reason = error.GetBaseException().ToString(), assemblies = hashes
    }));
    return 41;
}
var native = editor.GetType("PixieEditor.Native.EngineSdk", throwOnError: true)!;
var library = editor.GetType("PixieEditor.Native.GameLibrary", throwOnError: true)!;
const BindingFlags flags = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;
object selected;
try
{
    selected = native.GetMethod("Load", flags)!.Invoke(null,
        new object?[] { sdkRoot, "authoring", "Release", "fixture", args[2], args[3], args[4] })!;
}
catch (TargetInvocationException error)
    when (error.GetBaseException().Message == "The selected SDK manifest changed across the Editor restart.")
{
    Console.WriteLine(JsonSerializer.Serialize(new {
        rejected = "incompatible-sdk", observed = Hash(Path.Combine(sdkRoot, "sdk.json")), expected = args[4]
    }));
    return 42;
}
string Field(string name) => (string)native.GetProperty(name)!.GetValue(selected)!;
var runtime = Field("RuntimePath");
if (!Path.IsPathFullyQualified(runtime) || !runtime.StartsWith(sdkRoot + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
    throw new InvalidOperationException("Unexpected runtime path");
library.GetMethod("SelectSdk", flags)!.Invoke(null, new[] { selected });
library.GetMethod("Use", flags)!.Invoke(null, new[] { runtime });
if (!(bool)library.GetProperty("IsLoaded", flags)!.GetValue(null)!)
    throw new InvalidOperationException("No runtime loaded by PixieEditor");
if (args.Length == 8)
{
    // A private selector used by the independent verifier. The parent changes
    // it while this same process retains its assembly and native loader state.
    if (File.ReadAllText(args[6]) != Field("ManifestSha256")) return 5;
    File.WriteAllText(args[7], Environment.ProcessId.ToString());
    if (Console.ReadLine() != "observe") return 6;
    var requested = File.ReadAllText(args[6]);
    var stillLoaded = (bool)library.GetProperty("IsLoaded", flags)!.GetValue(null)!;
    var observed = Field("ManifestSha256");
    Console.WriteLine(JsonSerializer.Serialize(new {
        pid = Environment.ProcessId, requested, observed, stillLoaded, engineSha256 = Hash(runtime),
        contract = (string?)testEntry?.GetMethod("Read")!.Invoke(null, null), assemblies = hashes
    }));
    return 0;
}
Console.WriteLine(JsonSerializer.Serialize(new {
    sdkId = Field("Id"), sdkBuildId = Field("BuildId"), manifestSha256 = Field("ManifestSha256"),
    enginePath = runtime, engineSha256 = Hash(runtime), assemblies = hashes,
    mode = "editor-native-loader", generation = args[5], contract
}));
return 0;

static string Hash(string path)
{
    using var stream = File.OpenRead(path);
    return Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
}
