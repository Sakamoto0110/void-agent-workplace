using System.IO;
using System.Text.Json;

namespace Vaw.Setup;

internal static partial class ClaudeSessionFolders
{
    // Only Claude Desktop's explicit deletion marker is evidence. The absence of
    // a local record, a closed window or a failed read cannot revoke a pairing.
    internal static DateTimeOffset? DeletedAt(Guid desktop)
    {
        if (desktop == Guid.Empty) return null;
        try
        {
            var scopes = DeletionScopes().Distinct(Paths).ToArray();
            var name = $"local_{desktop:D}";
            string? marker = null;
            foreach (var scope in scopes)
            {
                var path = Path.Combine(scope, $"deleted_{desktop:D}");
                if (!DeletionEntryExists(path, directory: false)) continue;
                if (marker != null) return null;
                marker = path;
            }
            if (marker == null) return null;

            using var stream = File.Open(marker, FileMode.Open, FileAccess.Read, FileShare.Read);
            Span<byte> digits = stackalloc byte[13];
            if (stream.Length != digits.Length) return null;
            stream.ReadExactly(digits);
            long milliseconds = 0;
            foreach (byte digit in digits)
            {
                if (digit is < (byte)'0' or > (byte)'9') return null;
                milliseconds = milliseconds * 10 + digit - '0';
            }
            if (digits[0] == '0' || stream.ReadByte() != -1) return null;
            var time = DateTimeOffset.FromUnixTimeMilliseconds(milliseconds);
            if (time > DateTimeOffset.UtcNow) return null;

            foreach (var scope in scopes)
            {
                if (DeletionEntryExists(Path.Combine(scope, name + ".json"), directory: false) ||
                    ArchivedOrUnknown(scope, name)) return null;
            }
            return time;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException
            or ArgumentException or NotSupportedException or JsonException or System.Security.SecurityException)
        {
            return null;
        }
    }

    // Unlike discovery, deletion needs a complete view of the profile roots.
    // Skipping an inaccessible account could hide a live or archived session.
    private static IEnumerable<string> DeletionScopes()
    {
        static string Root(string variable)
        {
            string? root = Environment.GetEnvironmentVariable(variable);
            if (root == null || !Path.IsPathFullyQualified(root) || !Regular(new DirectoryInfo(root)))
                throw new IOException();
            return root;
        }

        string data = Path.Combine(Root("LOCALAPPDATA"), "Claude-Data");
        string roaming = Path.Combine(Root("APPDATA"), "Claude");
        var profiles = DeletionEntryExists(data, directory: true)
            ? Directory.EnumerateDirectories(data, "claude_*") : [];
        foreach (var profile in profiles.Append(roaming))
        {
            if (!DeletionEntryExists(profile, directory: true)) continue;
            string sessions = Path.Combine(profile, "claude-code-sessions");
            if (!DeletionEntryExists(sessions, directory: true)) continue;
            foreach (var account in Directory.EnumerateDirectories(sessions))
            {
                if (!Regular(new DirectoryInfo(account))) throw new IOException();
                foreach (var scope in Directory.EnumerateDirectories(account))
                {
                    if (!Regular(new DirectoryInfo(scope))) throw new IOException();
                    yield return scope;
                }
            }
        }
    }

    private static bool DeletionEntryExists(string path, bool directory)
    {
        FileAttributes flags;
        try { flags = File.GetAttributes(path); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return false; }
        if (flags.HasFlag(FileAttributes.Directory) != directory || flags.HasFlag(FileAttributes.ReparsePoint))
            throw new IOException();
        return true;
    }

    private static bool ArchivedOrUnknown(string scope, string name)
    {
        var index = Path.Combine(scope, "archived-sessions.idx");
        if (!DeletionEntryExists(index, directory: false)) return false;
        using var stream = File.Open(index, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (stream.Length > 1024 * 1024) return true;
        using var doc = JsonDocument.Parse(stream, new JsonDocumentOptions { AllowDuplicateProperties = false });
        var root = doc.RootElement;
        if (!root.TryGetProperty("v", out var version) || !version.TryGetInt32(out var v) || v != 1 ||
            !root.TryGetProperty("archived", out var ids)) return true;
        return ids.EnumerateArray().Any(id => id.GetString() is not { } value || Paths.Equals(value, name));
    }
}
