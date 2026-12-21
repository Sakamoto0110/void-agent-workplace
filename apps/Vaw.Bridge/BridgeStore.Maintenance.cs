using System.IO;
using System.Text.Json;

namespace Vaw.Bridge;

internal sealed partial class BridgeStore
{
    // A long-lived server and each individual SQLite connection hold shared leases.
    // The maintenance owner publishes the stop request first and must then acquire
    // this same file exclusively before it can claim that all readers have drained.
    internal FileStream AcquireBridgeLease()
    {
        CheckMaintenance();
        if (owner != null || Owners() == null) _ = Database;
        string directory = Path.Combine(Runtime, "mcp");
        Directory.CreateDirectory(directory);
        string path = Path.Combine(directory, "bridge.lock");
        _ = StateExists(path);
        var lease = new FileStream(path, FileMode.OpenOrCreate, FileAccess.Read, FileShare.Read);
        try
        {
            CheckMaintenance();
            return lease;
        }
        catch
        {
            lease.Dispose();
            throw;
        }
    }

    private void CheckMaintenance()
    {
        const string unavailable = "Bridge access is suspended during maintenance.";
        bool found = false;
        foreach (string name in new[] { "installations", ".local" })
        {
            string directory = Path.Combine(Runtime, name);
            if (new DirectoryInfo(directory).LinkTarget != null ||
                StateExists(Path.Combine(directory, "bridge.pause")))
                throw new InvalidOperationException(unavailable);
            string window = Path.Combine(directory, "maintenance-window.json");
            if (!StateExists(window)) continue;
            if (found) throw new InvalidOperationException("Conflicting maintenance records.");
            found = true;
            try
            {
                using var document = JsonDocument.Parse(File.ReadAllText(window),
                    new JsonDocumentOptions { AllowDuplicateProperties = false });
                if (document.RootElement.ValueKind != JsonValueKind.Object ||
                    !document.RootElement.TryGetProperty("status", out var state) ||
                    state.ValueKind != JsonValueKind.String || state.GetString() != "completed")
                    throw new InvalidOperationException(unavailable);
            }
            catch (JsonException error) { throw new InvalidOperationException(unavailable, error); }
        }
    }
}
