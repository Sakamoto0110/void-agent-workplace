using System;
using System.IO;
using System.Security.Cryptography;

namespace Vaw.Deployment;

// Shared by the panel and agent. Both callers reject non-canonical and linked
// paths before reading this file. Pin the x64 shell shipped by Publish-VawSetup.
internal static class InstalledSetupShell
{
    const string PowerShell769 = "2A6769A3330DC1084D0154BFDE7D164AB750CA7F700F313F9D417C1BE78B2233";

    internal static bool Matches(string runtime, string path)
    {
        if (!path.Equals(Path.Combine(runtime, "tools", "powershell", "pwsh.exe"),
                StringComparison.OrdinalIgnoreCase)) return false;
        using var stream = File.OpenRead(path);
        return Convert.ToHexString(SHA256.HashData(stream)) == PowerShell769;
    }
}
