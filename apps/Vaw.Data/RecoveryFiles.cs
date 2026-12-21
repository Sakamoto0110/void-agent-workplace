using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Vaw.Data;

// The lab uses a trusted local Windows directory. FileShare.None must deny
// SQLite opens, including opens from other processes, for the whole capture.
internal sealed class RecoveryFiles : IDisposable
{
    private const string StagingPrefix = ".vaw-recovery-";
    private readonly List<FileStream> held = [];

    // FILE_STANDARD_INFO includes the number of names for the opened file.
    [StructLayout(LayoutKind.Sequential)]
    private struct StandardInfo
    {
        public long AllocationSize, EndOfFile;
        public uint NumberOfLinks;
        public byte DeletePending, Directory;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle handle, int infoClass,
        out StandardInfo info, int size);

    internal static void CheckName(string name)
    {
        var device = name.Split('.')[0].TrimEnd().ToUpperInvariant();
        if (name.Length == 0 || name[^1] is '.' or ' ' || name.Contains('~') ||
            name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
            name.StartsWith(StagingPrefix, StringComparison.OrdinalIgnoreCase) ||
            device is "CON" or "PRN" or "AUX" or "NUL" or "CONIN$" or "CONOUT$" ||
            (device.Length == 4 && device[..3] is "COM" or "LPT" && "123456789¹²³".Contains(device[3])))
            throw new InvalidDataException("Unsafe recovery path component.");
    }

    internal static string Folder(string path, bool destination = false)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("Cold capture requires Windows sharing locks.");
        if (!Path.IsPathFullyQualified(path) || !char.IsAsciiLetter(path[0]) || path[1] != ':' ||
            new DriveInfo(path[..2]).DriveType is not (DriveType.Fixed or DriveType.Removable))
            throw new InvalidDataException("Expected an absolute local directory.");
        string full = Path.TrimEndingDirectorySeparator(path.Replace('/', Path.DirectorySeparatorChar));
        foreach (string name in full[3..].Split(Path.DirectorySeparatorChar)) CheckName(name);
        if (destination && Path.Exists(full)) throw new IOException("Recovery requires a new directory.");
        for (var d = new DirectoryInfo(destination ? Path.GetDirectoryName(full)! : full); d != null; d = d.Parent)
            if ((File.GetAttributes(d.FullName) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != FileAttributes.Directory)
                throw new IOException("Recovery requires ordinary directories without links.");
        return full;
    }

    internal static void Outside(string source, string destination)
    {
        if (destination.StartsWith(source + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            throw new IOException("Choose an isolated destination outside the source.");
    }

    internal static void ExactEntries(string folder, IEnumerable<string> expected)
    {
        var names = Directory.EnumerateFileSystemEntries(folder).Select(Path.GetFileName);
        if (!names.Order(StringComparer.Ordinal).SequenceEqual(expected.Order(StringComparer.Ordinal)))
            throw new InvalidDataException("Unexpected or missing recovery files. Close writers and check for sidecars.");
    }

    internal FileStream Hold(string path)
    {
        if ((File.GetAttributes(path) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0)
            throw new InvalidDataException("Expected an ordinary database or manifest file.");
        var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None);
        held.Add(stream);
        const int fileStandardInfo = 1;
        if (!GetFileInformationByHandleEx(stream.SafeFileHandle, fileStandardInfo, out var info, Marshal.SizeOf<StandardInfo>()) ||
            info.NumberOfLinks != 1 || info.DeletePending != 0)
            throw new IOException("Recovery requires a stable file with exactly one name.");
        return stream;
    }

    // Publish by same-parent rename. A crash can leave an unpublished staging
    // folder, which Folder refuses as input. Never merge into an existing tree.
    internal static void Publish(string destination, Action<string> populate)
    {
        var parent = Path.GetDirectoryName(destination)!;
        string stage = Path.Combine(parent, StagingPrefix + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(stage);
        try
        {
            populate(stage);
            Directory.Move(stage, destination);
        }
        catch
        {
            if (Directory.Exists(stage) && new DirectoryInfo(stage).LinkTarget == null)
                Directory.Delete(stage, true);
            throw;
        }
    }

    public void Dispose()
    {
        foreach (var file in held) file.Dispose();
    }
}
