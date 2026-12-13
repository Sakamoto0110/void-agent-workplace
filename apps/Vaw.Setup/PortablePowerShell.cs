using System.IO;
using System.IO.Compression;
using System.Net.Http;
using System.Security.Cryptography;

namespace Vaw.Setup;

internal static class PortablePowerShell
{
    private const string Version = "7.6.9";
    private const string ArchiveName = "PowerShell-7.6.9-win-x64.zip";
    private const string Sha256 = "CE7484804C0F0AD4DDA10C958E71ACDAF7EEBFB22505C1B480F89E0E9F1DA94D";
    private static string Store => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "VAW", "Setup", "powershell", Version);

    public static IEnumerable<string> RepairedExecutables() =>
        Directory.Exists(Store) ? Directory.EnumerateDirectories(Store).Reverse().Select(path => Path.Combine(path, "pwsh.exe")) : [];

    public static async Task<string> RepairAsync(string? localArchive)
    {
        Directory.CreateDirectory(Store);
        string attempt = Path.Combine(Store, Guid.NewGuid().ToString("N"));
        string archive = localArchive ?? attempt + ".zip";
        try
        {
            if (localArchive is null)
            {
                using var client = new HttpClient { Timeout = TimeSpan.FromMinutes(4) };
                using var response = await client.GetAsync(
                    $"https://github.com/PowerShell/PowerShell/releases/download/v{Version}/{ArchiveName}");
                response.EnsureSuccessStatusCode();
                await using var output = File.Create(archive);
                await response.Content.CopyToAsync(output);
            }
            await using (var input = File.OpenRead(archive))
            {
                if (Convert.ToHexString(await SHA256.HashDataAsync(input)) != Sha256)
                    throw new InvalidOperationException("The archive SHA-256 does not match the official PowerShell 7.6.9 Windows x64 release.");
            }
            await Task.Run(() => ZipFile.ExtractToDirectory(archive, attempt));
            string executable = Path.Combine(attempt, "pwsh.exe");
            var checkedPath = await VawClient.FindPowerShellAsync(executable);
            if (!string.Equals(checkedPath, executable, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("The repaired portable PowerShell could not start.");
            return executable;
        }
        finally
        {
            if (localArchive is null) File.Delete(archive);
        }
    }
}
