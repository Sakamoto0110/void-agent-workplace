using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public sealed partial class DataStore
{
    private readonly InstanceDefinition? managed;
    private const int Items = 128, Bytes = 1048576, AgeMs = 5000;

    // The managed format always has a role. An ownerless laboratory database
    // has no implicit right to become the machine router.
    public static DataStore CreateManaged(string directory, InstanceDefinition definition)
    {
        var spec = definition.Checked();
        if (!Directory.Exists(directory))
            Directory.CreateDirectory(RecoveryFiles.Folder(directory, true));
        string folder = RecoveryFiles.Folder(directory);
        RecoveryFiles.ExactEntries(folder, []);
        var store = new DataStore(folder, spec.Owner, null, static db => new NekoSession(db), spec, true);
        try
        {
            store.OpenBuffers().Dispose();
            BindBuffers(folder, spec, store.StoreId);
            return store;
        }
        catch { store.Dispose(); throw; }
    }

    public static DataStore OpenManaged(string directory, InstanceDefinition definition)
    {
        var spec = definition.Checked();
        VerifyManaged(directory, spec);
        return new DataStore(RecoveryFiles.Folder(directory), spec.Owner, null,
            static db => new NekoSession(db), spec, false);
    }

    public WriteRing OpenBuffers() => new(this,
        managed?.Slots ?? throw new InvalidOperationException("Not a managed store."),
        Items, Bytes, TimeSpan.FromMilliseconds(AgeMs));

    // The script holds the Bridge reader lease during online queries and refresh.
    // A cold inventory check would reject a legitimate concurrent SQLite WAL.
    public static DataStore OpenDocuments(string directory, InstanceDefinition definition)
    {
        if (definition.DocumentRoots.Length == 0)
            throw new InvalidDataException("No local document namespaces.");
        if (definition.WorkspaceDocuments.Length != 0 && !StringComparer.OrdinalIgnoreCase.Equals(
                Path.GetFullPath(directory), Path.GetFullPath(".governance/databases", definition.WorkspaceDocuments[0].Root)))
            throw new InvalidDataException("Workspace projection points to another installation.");
        return OpenLocal(directory, definition);
    }

    private static DataStore OpenLocal(string directory, InstanceDefinition definition)
    {
        var spec = definition.Checked();
        if (spec.Kind == "global")
            throw new InvalidDataException("Local operations cannot target the machine router.");
        var folder = RecoveryFiles.Folder(directory);
        foreach (string suffix in new[] { "", "-shm", "-wal", "-journal" })
        {
            var file = new FileInfo(Path.Combine(folder, "main.sqlite" + suffix));
            if (file.LinkTarget != null || file.Exists && file.Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw new InvalidDataException("Linked local database.");
        }
        return new DataStore(folder, spec.Id, null, static db => new NekoSession(db), spec, false);
    }

    internal void CheckDocumentIdentity(SqliteTransaction tx)
    {
        if (managed != null && (managed.Kind == "global" || VerifyIdentity(Db, tx, managed) != StoreId))
            throw new InvalidDataException("Document access requires a matching local instance.");
    }

    private static void InitializeManaged(SqliteConnection db, SqliteTransaction tx, InstanceDefinition spec)
    {
        if (spec.Kind == "global")
        {
            InitializeBase(db, tx, null);
            db.Exec("""
                CREATE TABLE installation_routes(
                    id TEXT PRIMARY KEY, kind TEXT NOT NULL CHECK(kind IN ('project','workspace')),
                    parent_id TEXT REFERENCES installation_routes(id) DEFERRABLE INITIALLY DEFERRED,
                    governance_id TEXT UNIQUE NOT NULL, CHECK(parent_id IS NULL OR kind='project')) STRICT;
                CREATE TABLE incident_codes(
                    component TEXT NOT NULL, code TEXT NOT NULL, PRIMARY KEY(component,code)) STRICT;
                INSERT INTO incident_codes VALUES ('database','database.integrity'),('database','database.unavailable'),
                    ('database','database.migration'),('documentation','documentation.unavailable'),
                    ('fts','fts.corrupt'),('retrieval','retrieval.unavailable'),('bridge','bridge.unavailable');
                CREATE TABLE logs(
                    event_id TEXT PRIMARY KEY REFERENCES events(id),
                    severity TEXT NOT NULL CHECK(severity IN ('error','fatal')), code TEXT NOT NULL,
                    duration_ms INTEGER NOT NULL CHECK(duration_ms>=0), component TEXT NOT NULL,
                    FOREIGN KEY(component,code) REFERENCES incident_codes(component,code)) STRICT;
                CREATE TABLE bridge_audit(
                    id TEXT PRIMARY KEY NOT NULL, installation TEXT NOT NULL, pair TEXT NOT NULL,
                    action TEXT NOT NULL CHECK(action IN ('created','closed','joined','removed','uninstalled')),
                    time TEXT NOT NULL) STRICT;
                """, tx);
            ReplaceRoutes(db, tx, spec);
        }
        else
        {
            InitializeV1(db, tx, spec.Id);
            StorageSchema.Upgrade(db, tx);
        }
        BindManaged(db, tx, spec);
    }

    private static void BindManaged(SqliteConnection db, SqliteTransaction tx, InstanceDefinition spec)
    {
        db.Exec("""
            CREATE TABLE instance_meta(singleton INTEGER PRIMARY KEY CHECK(singleton=1),
                kind TEXT NOT NULL CHECK(kind IN ('global','project','workspace')),installation TEXT NOT NULL) STRICT;
            INSERT INTO instance_meta VALUES(1,$p0,$p1);
            CREATE INDEX IF NOT EXISTS managed_events_time ON events(installation,processed_at);
            PRAGMA user_version=3;
            """, tx, spec.Kind, spec.Id);
        if (spec.Kind == "global") return;
        db.Exec("""
            CREATE TABLE document_scopes(
              scope TEXT PRIMARY KEY COLLATE NOCASE, repository TEXT NOT NULL,
              root TEXT NOT NULL UNIQUE COLLATE NOCASE) STRICT;
            """, tx);
        foreach (var s in spec.Scopes)
            db.Exec("INSERT INTO document_scopes VALUES($p0,$p1,$p2)", tx, s.Id, s.Repository, s.Root);
        InitializeBridge(db, tx, spec);
        InitializeArtifactLedger(db, tx);
    }

    private static void ReplaceRoutes(SqliteConnection db, SqliteTransaction tx, InstanceDefinition spec)
    {
        db.Exec("DELETE FROM installation_routes", tx);
        foreach (var r in spec.Routes)
            db.Exec("INSERT INTO installation_routes VALUES($p0,$p1,$p2,$p3)", tx,
                r.Id, r.Kind, r.ParentId, r.GovernanceId);
    }

    private static void ValidateIndicator(Envelope item, InstanceDefinition definition, bool historical = false)
    {
        if (item.Kind != "log" || item.Version != 2 ||
            (!historical && item.InstallationId != "global" && !definition.Routes.Any(r => r.Id == item.InstallationId)) ||
            item.Body.GetProperty("severity").GetString() is not ("error" or "fatal") ||
            (item.Body.GetProperty("component").GetString(), item.Body.GetProperty("code").GetString()) is not
                (("database", "database.integrity" or "database.unavailable" or "database.migration") or
                 ("documentation", "documentation.unavailable") or ("fts", "fts.corrupt") or
                 ("retrieval", "retrieval.unavailable") or ("bridge", "bridge.unavailable")))
            throw new InvalidDataException("Only registered infrastructure incidents can enter the global queue.");
    }

    internal static string VerifyIdentity(SqliteConnection db, SqliteTransaction? tx, InstanceDefinition spec,
        bool checkRoutes = true)
    {
        if (db.Value("PRAGMA user_version", tx) != "3" ||
            db.Value("SELECT singleton FROM instance_meta WHERE kind=$p0 AND installation=$p1", tx,
                spec.Kind, spec.Id) != "1") throw new InvalidDataException("Unexpected instance identity or version.");
        string? id = db.Value("SELECT id FROM store_meta WHERE singleton=1 AND owner IS $p0", tx, spec.Owner);
        if (!Guid.TryParseExact(id, "N", out var key) || key == Guid.Empty)
            throw new InvalidDataException("Unexpected store identity.");
        if (spec.Kind == "global")
        {
            if (db.Value("""
                SELECT name FROM sqlite_schema WHERE type IN ('table','view','trigger') AND
                    name NOT IN ('store_meta','ring_config','events','buffer_timeouts','installation_routes',
                    'logs','incident_codes','bridge_audit','instance_meta') LIMIT 1
                """, tx) != null || db.Value("SELECT 1 FROM events WHERE kind<>'log' LIMIT 1", tx) != null)
                throw new InvalidDataException("The router contains unsupported data.");
            db.Exec("SELECT id,installation,pair,action,time FROM bridge_audit LIMIT 0", tx);
            if (checkRoutes)
            {
                using var command = db.Cmd("SELECT id,kind,parent_id,governance_id FROM installation_routes ORDER BY id", tx);
                using var rows = command.ExecuteReader();
                foreach (var r in spec.Routes)
                    if (!rows.Read() || rows.GetString(0) != r.Id || rows.GetString(1) != r.Kind ||
                        (rows.IsDBNull(2) ? null : rows.GetString(2)) != r.ParentId || rows.GetString(3) != r.GovernanceId)
                        throw new RouteSnapshotChangedException();
                if (rows.Read()) throw new RouteSnapshotChangedException();
            }
        }
        else
        {
            using var command = db.Cmd("SELECT scope,repository,root FROM document_scopes ORDER BY scope COLLATE BINARY", tx);
            using var rows = command.ExecuteReader();
            foreach (var s in spec.Scopes)
                if (!rows.Read() || rows.GetString(0) != s.Id || rows.GetString(1) != s.Repository ||
                    !StringComparer.OrdinalIgnoreCase.Equals(rows.GetString(2), s.Root))
                    throw new InvalidDataException("Wrong document scope, repository or checkout.");
            if (rows.Read()) throw new InvalidDataException("Unexpected document scope.");
        }
        return id;
    }
}
