using System.IO;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

internal sealed partial class BridgeStore
{
    private sealed record Owner(string InstallationId, string GovernanceId, string Scope, string Kind, string Root, string[] Projects)
    {
        // Only the enclosing catalog selects the layout. Never let one entry
        // redirect a session or carry a pre-transition connection across it.
        internal bool Integrated { get; init; }
    }
    private sealed record Catalog(int SchemaVersion, Owner[] Installations);
    private readonly Owner? owner;
    private readonly string? retiring;
    private BridgeStore(string runtime, Owner selected, string? retirement = null) : this(runtime)
        => (owner, retiring) = (selected, retirement);

    private static InvalidOperationException MissingOwner() =>
        new("Bridge storage cannot verify the installation. Check its registration and local store.");

    internal static void CheckStoragePath(string file)
    {
        for (var parent = Directory.GetParent(file); parent is not null; parent = parent.Parent)
            if (parent.LinkTarget != null || (parent.Exists && parent.Attributes.HasFlag(FileAttributes.ReparsePoint)))
                throw new InvalidOperationException("Linked Bridge directories are unsupported.");
        bool exists = StateExists(file);
        foreach (var suffix in new[] { "-wal", "-shm", "-journal" })
            if (StateExists(file + suffix) && !exists)
                throw new InvalidOperationException("Bridge sidecars exist without their database.");
    }

    private static readonly JsonSerializerOptions StorageJson = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, AllowDuplicateProperties = false
    };

    private static string Canonical(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || !Path.IsPathFullyQualified(path)) throw MissingOwner();
        return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
    }

    private Owner[]? Owners()
    {
        var manifest = Path.Combine(Runtime, "mcp", "bridge-scopes.json");
        var required = Path.Combine(Runtime, "mcp", "bridge-scoped.required");
        CheckStoragePath(manifest);
        bool active = StateExists(required);
        if (!StateExists(manifest))
        {
            if (active || owner != null || StateExists(Path.Combine(Runtime, "mcp", "bridge-audit.sqlite")) ||
                StateExists(Path.Combine(Runtime, "databases", "main.sqlite")))
                throw MissingOwner();
            return null; // RC1, before an offline transition.
        }
        if (!active || !Guid.TryParseExact(File.ReadAllText(required).Trim(), "D", out var operation) ||
            operation == Guid.Empty) throw MissingOwner();
        Catalog? catalog;
        try { catalog = JsonSerializer.Deserialize<Catalog>(File.ReadAllBytes(manifest), StorageJson); }
        catch (JsonException) { throw MissingOwner(); }
        if (catalog is not { SchemaVersion: 1 or 2, Installations.Length: > 0 }) throw MissingOwner();
        var ids = new HashSet<Guid>();
        var scopes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var roots = new HashSet<string>(PathComparer);
        var projects = new HashSet<string>(PathComparer);
        foreach (var row in catalog.Installations)
        {
            if (row == null || !Guid.TryParseExact(row.InstallationId, "D", out var id) || id == Guid.Empty ||
                !ids.Add(id) || !Guid.TryParseExact(row.GovernanceId, "N", out var governance) || governance == Guid.Empty ||
                !ids.Add(governance) ||
                string.IsNullOrWhiteSpace(row.Scope) || !scopes.Add(row.Scope) || row.Kind is not ("project" or "workspace") ||
                !roots.Add(Canonical(row.Root)) || row.Projects is not { Length: > 0 } ||
                row.Projects.Any(p => !projects.Add(Canonical(p))) ||
                (row.Kind == "project" && (row.Projects.Length != 1 || !PathComparer.Equals(row.Projects[0], row.Root))) ||
                (row.Kind == "workspace" && row.Projects.Any(p =>
                    !PathComparer.Equals(Path.GetDirectoryName(Canonical(p)), Canonical(row.Root))))) throw MissingOwner();
        }
        return catalog.Installations.Select(row => row with { Integrated = catalog.SchemaVersion == 2 }).ToArray();
    }

    internal BridgeStore ForScope(string scope, string root)
    {
        var catalog = Owners();
        if (catalog == null) return this;
        var registered = catalog.SingleOrDefault(row => row.Scope == scope && PathComparer.Equals(row.Root, Canonical(root)));
        if (registered == null || (owner != null && (registered.InstallationId != owner.InstallationId ||
            registered.Integrated != owner.Integrated))) throw MissingOwner();
        return owner == null ? new BridgeStore(Runtime, registered) : this;
    }

    // Select one store by the checkout before inspecting any invitation or chat.
    // For a linked worktree the common Git directory identifies the main checkout.
    internal async Task<BridgeStore> ForCheckoutAsync(string checkout, CancellationToken token)
    {
        var catalog = Owners();
        if (catalog == null) return this;
        var top = await ReadGitAsync(checkout, "--show-toplevel", token);
        var common = await ReadGitAsync(checkout, "--git-common-dir", token);
        var main = Path.GetFileName(common) == ".git" ? Path.GetDirectoryName(common) : null;
        var candidates = catalog.SelectMany(row => row.Projects
            .Where(p => PathComparer.Equals(p, top) || PathComparer.Equals(p, main))
            .Select(p => (row, project: p))).ToArray();
        if (candidates.Length != 1) throw MissingOwner();
        var (selected, project) = candidates[0];
        var result = new BridgeStore(Runtime, selected);
        result.VerifyOwner();
        result.EnsureAllowed(selected.Scope, selected.Root, project, token);
        return result;
    }

    internal string? InstallationId => owner?.InstallationId;

    private void CheckSelection(string scope, string root, IEnumerable<string> projects)
    {
        if (owner != null && (owner.Scope != scope || !PathComparer.Equals(owner.Root, Canonical(root)) ||
            projects.Any(p => !owner.Projects.Contains(Canonical(p), PathComparer)))) throw MissingOwner();
    }

    private void VerifyOwner()
    {
        if (owner == null) throw MissingOwner();
        var selected = Owners()?.SingleOrDefault(row => row.InstallationId == owner.InstallationId);
        if (selected == null || selected.Integrated != owner.Integrated ||
            selected.Scope != owner.Scope || selected.Kind != owner.Kind ||
            selected.GovernanceId != owner.GovernanceId || !PathComparer.Equals(selected.Root, owner.Root) ||
            !owner.Projects.SequenceEqual(selected.Projects, PathComparer)) throw MissingOwner();
        string registry = Path.Combine(Runtime, "registry", "activations.json");
        CheckStoragePath(registry);
        try
        {
            using var json = JsonDocument.Parse(File.ReadAllBytes(registry), new JsonDocumentOptions { AllowDuplicateProperties = false });
            var entry = json.RootElement.GetProperty("activations").GetProperty(owner.Scope);
            var path = Path.Combine(owner.Root, ".governance", "state", "activation.json");
            CheckStoragePath(path);
            var marker = Path.Combine(owner.Root, ".governance", "state", "governance-origin.json");
            if (!StateExists(marker)) throw MissingOwner();
            using var proof = JsonDocument.Parse(File.ReadAllBytes(marker), new JsonDocumentOptions { AllowDuplicateProperties = false });
            if (proof.RootElement.GetProperty("id").GetString() != owner.Scope ||
                proof.RootElement.GetProperty("governanceId").GetString() != owner.GovernanceId) throw MissingOwner();
            if (entry.GetProperty("type").GetString() != owner.Kind ||
                entry.GetProperty("governanceId").GetString() != owner.GovernanceId ||
                !PathComparer.Equals(Canonical(entry.GetProperty("activationPath").GetString()!), path) ||
                (entry.TryGetProperty("deletionId", out var deletion) ? deletion.GetString() : null) != retiring ||
                (retiring == null && (Flag("deleted") || Flag("paused") || Flag("skillsDisabled") || !StateExists(path))))
                throw MissingOwner();
            if (retiring != null && entry.GetProperty("teardown").GetProperty("action").GetString() is not ("delete" or "purge"))
                throw MissingOwner();
            bool Flag(string key) => entry.TryGetProperty(key, out var value) && value.GetBoolean();
        }
        catch (Exception ex) when (ex is JsonException or KeyNotFoundException) { throw MissingOwner(); }
    }

    private string LocalDatabase()
    {
        VerifyOwner();
        var path = owner!.Integrated
            ? Path.Combine(owner.Root, ".governance", "databases", "main.sqlite")
            : Path.Combine(owner.Root, ".governance", "mcp", "bridge.sqlite");
        CheckStoragePath(path);
        if (!StateExists(path)) throw MissingOwner();
        return path;
    }

    // Bridge shares these files with VAW Data. The offline lifecycle alone
    // provisions or upgrades them. Check the role before touching any table.
    private static void VerifyInstance(SqliteConnection db, SqliteTransaction? tx, Owner? local)
    {
        using var version = Sql(db, tx, "PRAGMA user_version");
        if (version.ExecuteScalar() is not 3L) throw MissingOwner();
        using var check = Sql(db, tx, """
            SELECT s.id FROM store_meta AS s CROSS JOIN instance_meta AS i
            WHERE s.singleton=1 AND i.singleton=1 AND s.owner IS $owner
                AND i.kind=$kind AND i.installation=$scope
                AND (SELECT count(*) FROM store_meta)=1 AND (SELECT count(*) FROM instance_meta)=1
            """, ("$owner", (object?)local?.Scope ?? DBNull.Value), ("$kind", local?.Kind ?? "global"),
            ("$scope", local?.Scope ?? "global"));
        if (!Guid.TryParseExact(check.ExecuteScalar() as string, "N", out var id) || id == Guid.Empty)
            throw MissingOwner();
    }

    private void VerifyLocalIdentity(SqliteConnection db, SqliteTransaction? tx)
    {
        if (owner == null) return;
        if (owner.Integrated) VerifyInstance(db, tx, owner);
        using var check = Sql(db, tx, "SELECT installation,scope,kind,version FROM bridge_identity");
        using var reader = check.ExecuteReader();
        if (!reader.Read() || reader.GetString(0) != owner.InstallationId || reader.GetString(1) != owner.Scope ||
            reader.GetString(2) != owner.Kind || (reader.GetInt32(3) != 1 && !(retiring != null && reader.GetInt32(3) == -1)) ||
            reader.Read()) throw MissingOwner();
    }

    // The activation controller must persist its existing, approved deletion
    // journal first. A fresh invocation can drain an interrupted outbox again.
    internal void RetireInstallation(string scope, string root, string deletionId)
    {
        if (!Guid.TryParseExact(deletionId, "N", out _)) throw MissingOwner();
        var catalog = Owners() ?? throw MissingOwner();
        var selected = catalog.SingleOrDefault(i => i.Scope == scope);
        if (selected == null)
        {
            if (catalog.Any(i => PathComparer.Equals(i.Root, root)) ||
                StateExists(Path.Combine(root, ".governance", "mcp", "bridge.sqlite")) ||
                (catalog[0].Integrated && StateExists(Path.Combine(root, ".governance", "databases", "main.sqlite"))))
                throw MissingOwner();
            return; // Unprovisioned installation or member. No independent store.
        }
        if (!PathComparer.Equals(selected.Root, Canonical(root))) throw MissingOwner();
        var bound = new BridgeStore(Runtime, selected, deletionId);
        bound.VerifyOwner();
        using var db = bound.Open();
        using (var tx = db.BeginTransaction())
        {
            bound.VerifyLocalIdentity(db, tx);
            var ids = new List<string>();
            using (var query = Sql(db, tx, "SELECT id,scope FROM pairing"))
            using (var rows = query.ExecuteReader())
                while (rows.Read())
                {
                    if (rows.GetString(1) != scope) throw MissingOwner();
                    ids.Add(rows.GetString(0));
                }
            foreach (var pair in ids) ClosePair(db, tx, scope, pair);
            using var disable = Sql(db, tx, "UPDATE bridge_scope SET enabled=0; UPDATE bridge_identity SET version=-1;");
            disable.ExecuteNonQuery();
            EnqueueUninstallAudit(db, tx);
            tx.Commit();
        }
        if (!bound.FlushLocalAudit(db, selected.InstallationId))
            throw new InvalidOperationException("Bridge retirement is waiting for the administrative audit.");
    }
}
