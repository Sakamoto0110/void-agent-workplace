using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Vaw.Data;

public static partial class InstanceLifecycle
{
    private static IEnumerable<string> Buffers(InstanceDefinition definition) =>
        Enumerable.Range(1, definition.Slots).Select(i => Path.Combine("buffers", $"b{i}.sqlite"));

    private static string Temporary(string parent)
    {
        string folder = Path.Combine(parent, ".vaw-data-stage-" + Guid.NewGuid().ToString("N"));
        RecoveryFiles.Folder(folder, true);
        return Directory.CreateDirectory(folder).FullName;
    }

    private static void DiscardStage(string stage)
    {
        // Only the private preparation area may be discarded. A pending or
        // previous generation never moves back to this name.
        if (Directory.Exists(stage) && new DirectoryInfo(stage).LinkTarget == null)
            Directory.Delete(stage, true);
    }

    private static void WriteManifest(string folder, Manifest manifest)
    {
        using var file = new FileStream(Path.Combine(folder, ManifestName), FileMode.CreateNew, FileAccess.Write);
        JsonSerializer.Serialize(file, manifest, Json);
        file.Flush(true);
    }

    private static Manifest ReadManifest(string folder, InstanceDefinition definition)
    {
        RecoveryFiles.Folder(folder);
        using var held = new RecoveryFiles();
        var file = held.Hold(Path.Combine(folder, ManifestName));
        if (file.Length > 4096) throw new InvalidDataException("Oversized recovery manifest.");
        var data = JsonSerializer.Deserialize<Manifest>(file, Json);
        if (data is not { Type: Format, Before.Length: 64, Target.Length: 64 } || data.Kind != definition.Kind ||
            data.Owner != definition.Id || data.CreatedAt == default ||
            data.Operation is not ("backup" or "update" or "repair" or "restore" or "delete" or "recreate") ||
            (data.Operation is "backup" or "delete" ? data.After != null : data.After?.Length != 64))
            throw new InvalidDataException("Wrong snapshot identity or invalid recovery manifest.");
        return data;
    }

    // Lock the full source set before copying the first byte, including every
    // buffer. The digest covers the ordered file names and each file's digest.
    private static string Snapshot(string source, InstanceDefinition definition, string? destination = null)
    {
        // Direct pre-v3 stores had no ring. The explicit upgrade checks the
        // old ring_config before provisioning. V3 never infers missing slots.
        RecoveryFiles.Folder(source);
        bool direct = !Path.Exists(Path.Combine(source, "buffers"));
        string[] names = direct ? ["main.sqlite"] : ["main.sqlite", .. Buffers(definition)];
        void CheckLayout()
        {
            RecoveryFiles.Folder(source);
            if (direct)
            {
                RecoveryFiles.ExactEntries(source, names);
                return;
            }
            RecoveryFiles.ExactEntries(source, ["main.sqlite", "buffers"]);
            string buffers = RecoveryFiles.Folder(Path.Combine(source, "buffers"));
            RecoveryFiles.ExactEntries(buffers, names.Skip(1).Select(name => Path.GetFileName(name)));
        }
        CheckLayout();
        if (direct)
        {
            using (var guard = new RecoveryFiles()) guard.Hold(Path.Combine(source, "main.sqlite"));
            if (Schema(source) is not (1 or 2))
                throw new InvalidDataException("Only a legacy direct instance may omit buffers.");
        }
        using var held = new RecoveryFiles();
        var files = names.Select(name => held.Hold(Path.Combine(source, name))).ToArray();
        CheckLayout();
        if (destination != null)
        {
            RecoveryFiles.Folder(destination, true);
            Directory.CreateDirectory(direct ? destination : Path.Combine(destination, "buffers"));
        }
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        foreach (var (file, name) in files.Zip(names))
        {
            byte[] digest = SHA256.HashData(file);
            hash.AppendData(Encoding.UTF8.GetBytes(name));
            hash.AppendData(digest);
            if (destination == null) continue;
            string target = Path.Combine(destination, name);
            file.Position = 0;
            using (var copy = new FileStream(target, FileMode.CreateNew, FileAccess.Write))
            {
                file.CopyTo(copy);
                copy.Flush(true);
            }
            using var check = File.OpenRead(target);
            if (!SHA256.HashData(check).SequenceEqual(digest)) throw new IOException("Incomplete cold copy.");
        }
        return Convert.ToHexString(hash.GetHashAndReset());
    }

    private static string Capture(string path, string destination, string target, InstanceDefinition definition)
    {
        string stage = Temporary(Path.GetDirectoryName(destination)!);
        try
        {
            string copy = Path.Combine(stage, "store");
            string digest = Snapshot(path, definition, copy);
            DataStore.VerifyManaged(copy, definition);
            WriteManifest(stage, new(Format, definition.Kind, definition.Id, "backup", target, digest,
                null, DateTimeOffset.UtcNow));
            Directory.Move(stage, destination);
            return "Backed up";
        }
        finally { DiscardStage(stage); }
    }

    private static string ReadBackup(string source, InstanceDefinition definition, string binding)
    {
        var manifest = ReadManifest(source, definition);
        if (manifest.Target != binding)
            throw new InvalidDataException("The recovery image belongs to a different target or document binding.");
        RecoveryFiles.ExactEntries(source, [ManifestName, "store"]);
        string folder = Path.Combine(source, "store");
        if (Snapshot(folder, definition) != manifest.Before)
            throw new InvalidDataException("Backup SHA-256 mismatch.");
        DataStore.VerifyManaged(folder, definition);
        return manifest.Before;
    }

    private static string Retain(string pending, string label)
    {
        string archive = Path.Combine(Path.GetDirectoryName(pending)!,
            ".vaw-data-" + label + "-" + Guid.NewGuid().ToString("N"));
        Directory.Move(pending, archive);
        return archive;
    }

    // Inject failures only in the test assembly. No environment variable or
    // command line switch can trigger a simulated interruption in a live tool.
    internal static Action<string>? Fault { get; set; }

    private static string Replace(string path, string pending, Manifest manifest, InstanceDefinition definition)
    {
        string previous = Path.Combine(pending, "store");
        string next = Path.Combine(pending, "next");
        bool moved = false, published = false;
        try
        {
            Directory.Move(path, previous);
            moved = true;
            Fault?.Invoke("after-retire");
            if (Snapshot(previous, definition) != manifest.Before)
                throw new IOException("The previous generation changed during publication.");
            if (manifest.After != null)
            {
                Directory.Move(next, path);
                published = true;
                Fault?.Invoke("after-publish");
                if (Snapshot(path, definition) != manifest.After) throw new IOException("Publication digest mismatch.");
                DataStore.VerifyManaged(path, definition);
            }
        }
        catch
        {
            // If an external writer prevents rollback, leave the journal and
            // both generations in place for an explicit recovery.
            if (published) Directory.Move(path, next);
            if (moved) Directory.Move(previous, path);
            Retain(pending, "aborted");
            throw;
        }
        string archive = Retain(pending, "previous");
        if (manifest.Operation is not ("delete" or "recreate"))
            return $"Applied {manifest.Operation}. Previous generation: {archive}";

        // The original is now detached. Only an approved deletion/recreation
        // may erase exactly these files. Never recursively purge an owner root.
        string retired = Path.Combine(archive, "store");
        if (Snapshot(retired, definition) != manifest.Before)
            throw new IOException($"Committed, but a changed retirement copy remains at {archive}.");
        foreach (string file in Buffers(definition)) File.Delete(Path.Combine(retired, file));
        Directory.Delete(Path.Combine(retired, "buffers"));
        File.Delete(Path.Combine(retired, "main.sqlite"));
        Directory.Delete(retired);
        File.Delete(Path.Combine(archive, ManifestName));
        Directory.Delete(archive);
        return manifest.Operation == "delete" ? "Deleted" : "Recreated";
    }

    private static string Recover(string path, string pending, string target, InstanceDefinition definition)
    {
        if (!Path.Exists(pending)) throw new InvalidOperationException("No interrupted replacement to recover.");
        Manifest manifest = ReadManifest(pending, definition);
        if (manifest.Target != target || manifest.Operation == "backup")
            throw new InvalidDataException("The recovery journal belongs to a different operation.");
        string previous = Path.Combine(pending, "store");
        string next = Path.Combine(pending, "next");
        bool moved = Path.Exists(previous), staged = Path.Exists(next);
        List<string> names = [ManifestName];
        if (moved) names.Add("store");
        if (staged) names.Add("next");
        RecoveryFiles.ExactEntries(pending, names);
        if ((moved && Snapshot(previous, definition) != manifest.Before) ||
            (staged && Snapshot(next, definition) != manifest.After))
            throw new InvalidDataException("Interrupted generation changed. Preserve it for inspection.");

        if (!Path.Exists(path) && moved)
        {
            Directory.Move(previous, path);
        }
        else
        {
            string digest = Snapshot(path, definition);
            if (digest != (moved ? manifest.After : manifest.Before) || moved && staged)
                throw new InvalidDataException("Recovery cannot identify the active generation.");
            if (moved) DataStore.VerifyManaged(path, definition);
        }
        // Recovery never resumes erasure, even after a confirmed delete.
        return $"Recovered. Preserved transition: {Retain(pending, "recovered")}";
    }
}
