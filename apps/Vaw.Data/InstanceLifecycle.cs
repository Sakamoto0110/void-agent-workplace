using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

/// <summary>
/// Offline lifecycle for one local Windows installation. The trusted caller resolves
/// the directory and definition from the same registration. Stop all writers first.
/// Preparation never upgrades a live file. A replacement publishes a verified copy.
/// </summary>
public static partial class InstanceLifecycle
{
    private const string Format = "vaw.instance.snapshot/1";
    private const string ManifestName = "manifest.json";
    private sealed record Manifest(string Type, string Kind, string Owner, string Operation,
        string Target, string Before, string? After, DateTimeOffset CreatedAt);

    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, AllowDuplicateProperties = false,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        RespectRequiredConstructorParameters = true, RespectNullableAnnotations = true
    };

    public static string Execute(string action, string directory, InstanceDefinition definition,
        string? backup = null, string? confirmation = null) =>
        Run(action, directory, definition, backup, confirmation, false);

    public static string ConfirmationFor(string action, string directory, InstanceDefinition definition,
        string? backup = null) => Run(action, directory, definition, backup, null, true);

    private static string Run(string action, string directory, InstanceDefinition definition,
        string? backup, string? confirmation, bool preview)
    {
        if (action is not ("create" or "check" or "backup" or "restore" or "update" or
            "repair" or "delete" or "recreate" or "recover"))
            throw new ArgumentException("Unknown instance operation.");
        if ((action is "backup" or "restore") != (backup != null))
            throw new ArgumentException("Only backup and restore require a backup directory.");
        definition = definition.Checked();
        var path = RecoveryFiles.Folder(directory, !Path.Exists(directory));
        var parent = Path.GetDirectoryName(path)!;
        string target = Hash(path.ToUpperInvariant());
        string pending = Path.Combine(parent, ".vaw-data-pending-" + target[..24]);
        using var mutex = new Mutex(false, @"Global\vaw-instance-" + target);
        try
        {
            if (!mutex.WaitOne(0)) throw new IOException("Another instance operation is running.");
        }
        catch (AbandonedMutexException) { /* Acquired. Check the on-disk transition below. */ }
        try
        {
            bool exists = Path.Exists(path);
            bool destructive = action is "delete" or "recreate" || action == "restore" && exists;
            if (!destructive && (preview || confirmation != null))
                throw new InvalidOperationException("This operation does not accept a destructive confirmation.");
            // The lock belongs to a path, even when the registration changes.
            // Recovery must also match the reviewed owner and document roots.
            string binding = Hash(JsonSerializer.Serialize(new {
                target, definition.Kind, definition.Id,
                scopes = definition.Scopes.Select(s => s with { Root = s.Root.ToUpperInvariant() })
            }, Json));
            if (action == "recover") return Recover(path, pending, binding, definition);
            if (Path.Exists(pending))
                throw new IOException("An interrupted operation needs explicit recovery before further changes.");
            if (!exists && action is not ("create" or "restore")) throw new DirectoryNotFoundException(path);
            if (backup != null)
            {
                backup = RecoveryFiles.Folder(backup, action == "backup");
                RecoveryFiles.Outside(path, backup);
                RecoveryFiles.Outside(backup, path);
                if (path.Equals(backup, StringComparison.OrdinalIgnoreCase) ||
                    pending.Equals(backup, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Choose a separate backup location.");
            }

            if (action == "backup") return Capture(path, backup!, binding, definition);
            string? before = exists ? Snapshot(path, definition) : null;
            if (action == "check" || action == "create" && exists)
            {
                DataStore.VerifyManaged(path, definition);
                return action == "check" ? "Verified" : "Already exists";
            }
            if (action == "repair" && Schema(path) != 3)
                throw new InvalidDataException("Use update for an owned legacy store.");
            if (action == "update" && Schema(path) == 3)
            {
                try
                {
                    DataStore.VerifyManaged(path, definition);
                    if (definition.Kind == "global" || HasArtifactLedger(path)) return "Already current";
                    // A pre-ledger local v3 owner is still valid. Install the extension
                    // only on the private copy prepared by this explicit update.
                }
                catch (RouteSnapshotChangedException) when (definition.Kind == "global")
                {
                    // Materialize the reviewed route changes in a separate copy.
                }
            }
            string? restored = action == "restore" ? ReadBackup(backup!, definition, binding) : null;
            if (destructive)
            {
                ConfirmIdentity(path, definition);
                var request = JsonSerializer.Serialize(new { action, target, definition, before, backup, restored }, Json);
                string required = $"{action.ToUpperInvariant()}:{definition.Id}:{Hash(request)}";
                if (preview) return required;
                if (!string.Equals(confirmation, required, StringComparison.Ordinal))
                    throw new InvalidOperationException("This action needs a matching confirmation for the current instance.");
            }

            // A unique staging directory never contains the original store. It
            // moves into the pending slot only after all preparation succeeds.
            string stage = Temporary(parent);
            string next = Path.Combine(stage, "next");
            try
            {
                switch (action)
                {
                    case "create" or "recreate":
                        DataStore.CreateManaged(next, definition).Dispose();
                        break;
                    case "restore":
                        if (Snapshot(Path.Combine(backup!, "store"), definition, next) != restored)
                            throw new IOException("Backup changed during restore.");
                        break;
                    case "repair" or "update":
                        if (Snapshot(path, definition, next) != before)
                            throw new IOException("Instance changed during preparation.");
                        DataStore.UpgradeManaged(next, definition, action == "update");
                        break;
                }
                string? after = null;
                if (action != "delete")
                {
                    DataStore.VerifyManaged(next, definition);
                    after = Snapshot(next, definition);
                }
                if (!exists)
                {
                    Directory.Move(next, path);
                    return action == "create" ? "Created" : "Restored";
                }
                if (before == after) return "Already current";
                var manifest = new Manifest(Format, definition.Kind, definition.Id, action,
                    binding, before!, after, DateTimeOffset.UtcNow);
                WriteManifest(stage, manifest);
                if (Snapshot(path, definition) != before)
                    throw new IOException("Instance changed before publication.");
                Directory.Move(stage, pending);
                return Replace(path, pending, manifest, definition);
            }
            finally { DiscardStage(stage); }
        }
        finally { mutex.ReleaseMutex(); }
    }

    private static string Hash(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));

    private static SqliteConnection ReadOnly(string file)
    {
        var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = new Uri(file).AbsoluteUri + "?immutable=1", Mode = SqliteOpenMode.ReadOnly, Pooling = false
        }.ToString());
        try
        {
            db.Open();
            db.Exec("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;");
            return db;
        }
        catch { db.Dispose(); throw; }
    }

    private static int Schema(string path)
    {
        using var db = ReadOnly(Path.Combine(path, "main.sqlite"));
        return int.Parse(db.Value("PRAGMA user_version")!);
    }

    private static bool HasArtifactLedger(string path)
    {
        using var db = ReadOnly(Path.Combine(path, "main.sqlite"));
        return DataStore.HasArtifactLedger(db);
    }

    // A destructive decision cannot select a different installation. A damaged
    // primary may still be identified as part of a VAW set by its intact ring.
    private static void ConfirmIdentity(string path, InstanceDefinition definition)
    {
        string main = Path.Combine(path, "main.sqlite");
        string? storeId = null;
        if (new FileInfo(main).Length != 0)
        {
            try
            {
                using var db = ReadOnly(main);
                storeId = DataStore.VerifyIdentity(db, null, definition);
                DataStore.VerifyBridge(db, definition);
            }
            catch (SqliteException e) when (e.SqliteErrorCode is 11 or 26) { /* Corrupt or unreadable header. */ }
        }
        if (storeId != null)
        {
            int index = 0;
            foreach (string file in Buffers(definition))
            {
                string buffer = Path.Combine(path, file);
                if (new FileInfo(buffer).Length != 0)
                {
                    try
                    {
                        using var slot = ReadOnly(buffer);
                        DataStore.VerifyBufferBinding(slot, definition, storeId, index);
                    }
                    catch (SqliteException e) when (e.SqliteErrorCode is 11 or 26) { /* Damaged slot, primary intact. */ }
                }
                index++;
            }
            return;
        }
        if (!Path.GetFileName(path).Equals("databases", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Unrecognized damaged instance.");
        var generations = new List<WriteRing.Generation>();
        string? owner = null;
        foreach (string file in Buffers(definition))
        {
            using var slot = ReadOnly(Path.Combine(path, file));
            owner ??= slot.Value("SELECT owner FROM segment WHERE singleton=1");
            if (!Guid.TryParseExact(owner, "N", out var id) || id == Guid.Empty ||
                slot.Value("PRAGMA user_version") != "1" || slot.Value("PRAGMA integrity_check") != "ok")
                throw new InvalidDataException("Unrecognized recovery set.");
            generations.Add(DataStore.InspectManagedBuffer(slot, definition, owner, generations.Count));
        }
        WriteRing.CheckOrder(generations, definition.Slots);
    }
}
