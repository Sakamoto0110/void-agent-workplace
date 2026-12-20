using System.IO;
using System.IO.Compression;
using System.Text.Json;
using Vaw.Bridge;

namespace Vaw.Setup;

internal static class BridgeExtension
{
    internal static void Export(string executable, string runtime, string destination)
    {
        if (!Path.IsPathFullyQualified(runtime) || !File.Exists(Path.Combine(runtime, "vaw.ps1")) ||
            !File.Exists(executable) || !Path.GetExtension(destination).Equals(".mcpb", StringComparison.OrdinalIgnoreCase) ||
            File.GetAttributes(executable).HasFlag(FileAttributes.ReparsePoint) ||
            File.Exists(Path.ChangeExtension(executable, ".dll")))
            throw new InvalidOperationException("Choose a .mcpb destination and use the installed single-file Bridge.");
        var manifest = new
        {
            manifest_version = "0.3", name = "vaw-bridge", version = BridgeRelease.Version,
            description = "Link a Claude conversation to an authorized VAW project or workspace.",
            author = new { name = "Void Agent Workplace" },
            server = new
            {
                type = "binary", entry_point = "server/Vaw.Bridge.exe",
                mcp_config = new { command = "${__dirname}/server/Vaw.Bridge.exe", args = new[] { "claude", runtime } }
            },
            compatibility = new { platforms = new[] { "win32" } }
        };
        string temporary = destination + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var file = File.Open(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            using (var archive = new ZipArchive(file, ZipArchiveMode.Create))
            {
                using (var stream = archive.CreateEntry("manifest.json").Open())
                    JsonSerializer.Serialize(stream, manifest);
                // The public tool is a single file. Never sweep logs, snapshots,
                // older binaries or unrelated files into a Desktop extension.
                archive.CreateEntryFromFile(executable, manifest.server.entry_point, CompressionLevel.NoCompression);
            }
            File.Move(temporary, destination, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }
}
