using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public sealed class RouteSnapshotChangedException() : IOException("The machine routing snapshot needs an explicit update.");

public sealed partial class DataStore
{
    // Maintenance inspects cold files. Immutable mode is valid only when
    // writers are stopped and the exact inventory excludes all WAL sidecars.
    private static SqliteConnection InspectFile(string path)
    {
        using (var held = new RecoveryFiles()) held.Hold(path);
        var db = new SqliteConnection(new SqliteConnectionStringBuilder {
            DataSource = new Uri(path).AbsoluteUri + "?immutable=1",
            Mode = SqliteOpenMode.ReadOnly, Pooling = false
        }.ToString());
        try
        {
            db.Open();
            db.Exec("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;");
            if (db.Value("PRAGMA integrity_check") != "ok" || db.Value("PRAGMA foreign_key_check") != null)
                throw new InvalidDataException("Database integrity check failed.");
            return db;
        }
        catch { db.Dispose(); throw; }
    }

    public static void VerifyManaged(string directory, InstanceDefinition definition)
    {
        var spec = definition.Checked();
        var folder = RecoveryFiles.Folder(directory);
        RecoveryFiles.ExactEntries(folder, ["main.sqlite", "buffers"]);
        var buffers = RecoveryFiles.Folder(Path.Combine(folder, "buffers"));
        RecoveryFiles.ExactEntries(buffers, Enumerable.Range(1, spec.Slots).Select(i => $"b{i}.sqlite"));
        using var db = InspectFile(Path.Combine(folder, "main.sqlite"));
        string id = VerifyIdentity(db, null, spec);
        if (db.Value("SELECT 1 FROM sqlite_schema WHERE name='managed_events_time' AND type='index'") != "1")
            throw new InvalidDataException("Missing managed index. An explicit repair is required.");
        db.Exec("SELECT id,installation,kind,digest FROM events LIMIT 0; SELECT payload,cancelled_at FROM buffer_timeouts LIMIT 0;");
        if (spec.Kind == "global")
        {
            using var command = db.Cmd("SELECT payload FROM buffer_timeouts");
            using var rows = command.ExecuteReader();
            while (rows.Read())
            {
                var item = Decode(rows.GetString(0));
                CheckId(item.Id);
                CheckId(item.InstallationId);
                CheckId(item.OperationId);
                Domain.Validate(item);
                ValidateIndicator(item, spec, historical: true);
            }
        }
        if (spec.Kind != "global")
        {
            StorageSchema.Verify(db, null, 2);
            VerifyBridge(db, spec);
            VerifyArtifactLedger(db, spec);
            if (db.Value("SELECT 1 FROM events WHERE installation<>$p0 LIMIT 1", null, spec.Id) != null)
                throw new InvalidDataException("Foreign event in local instance.");
            bool pack = HasPack(db, null);
            if (pack) VerifyPack(db, null, spec);
            if (pack || db.Value("SELECT name FROM sqlite_schema WHERE name='doc_inventory'") != null)
            {
                var roster = pack ? PackTable : "document_scopes";
                if (db.Value($"""
                    SELECT 1 FROM doc_inventory d WHERE NOT EXISTS (
                      SELECT 1 FROM {roster} s WHERE d.scope=s.scope AND d.repository=s.repository)
                    LIMIT 1
                    """) != null || db.Value("SELECT count(*) FROM doc_search") != db.Value("SELECT count(*) FROM doc_passage"))
                    throw new InvalidDataException("Invalid local documentation projection.");
            }
            if (db.Value("SELECT name FROM sqlite_schema WHERE name='bridge_identity'") != null &&
                db.Value("SELECT count(*) FROM bridge_identity WHERE scope=$p0 AND kind=$p1", null, spec.Id, spec.Kind) != "1")
                throw new InvalidDataException("Wrong local Bridge identity.");
        }
        if (db.Value("""
            SELECT 1 FROM ring_config WHERE singleton=1 AND slots=$p0 AND max_items=$p1 AND max_bytes=$p2 AND max_age=$p3
            """, null, spec.Slots, Items, Bytes, AgeMs) != "1")
            throw new InvalidDataException("Wrong buffer configuration.");
        var generations = new List<WriteRing.Generation>();
        for (int i = 0; i < spec.Slots; i++)
        {
            using var buffer = InspectFile(Path.Combine(buffers, $"b{i + 1}.sqlite"));
            generations.Add(InspectManagedBuffer(buffer, spec, id, i));
            if (spec.Kind != "global") continue;
            using var command = buffer.Cmd("SELECT payload FROM queue");
            using var rows = command.ExecuteReader();
            while (rows.Read())
            {
                var item = Decode(rows.GetString(0));
                Domain.Validate(item);
                ValidateIndicator(item, spec);
            }
        }
        WriteRing.CheckOrder(generations, spec.Slots);
    }

    // Only the lifecycle service calls this on its private candidate. No
    // automatic rebuild, ownership adoption or dropping damaged source tables.
    internal static void UpgradeManaged(string directory, InstanceDefinition definition, bool updating)
    {
        var spec = definition.Checked();
        string folder = RecoveryFiles.Folder(directory);
        var main = Path.Combine(folder, "main.sqlite");
        bool provision, legacy;
        string id;
        using (var probe = InspectFile(main))
        {
            string? version = probe.Value("PRAGMA user_version");
            if (version == "3") VerifyIdentity(probe, null, spec, false);
            else if (version is "1" or "2" && spec.Kind != "global" &&
                probe.Value("SELECT owner FROM store_meta WHERE singleton=1") == spec.Id)
                StorageSchema.Verify(probe, null, int.Parse(version));
            else throw new InvalidDataException("Cannot adopt an unknown, unowned or different database.");
            legacy = version != "3";
            provision = legacy && probe.Value("SELECT count(*) FROM ring_config") == "0";
            if (provision) RecoveryFiles.ExactEntries(folder, ["main.sqlite"]);
        }
        using (var db = Sql.Open(main, false))
        using (var tx = db.BeginTransaction())
        {
            if (db.Value("PRAGMA user_version", tx) != "3")
            {
                StorageSchema.Upgrade(db, tx);
                BindManaged(db, tx, spec);
            }
            else if (spec.Kind == "global") ReplaceRoutes(db, tx, spec);
            else if (updating && !HasArtifactLedger(db, tx)) InitializeArtifactLedger(db, tx);
            if (!updating || legacy || spec.Kind == "global")
                db.Exec("CREATE INDEX IF NOT EXISTS managed_events_time ON events(installation,processed_at); REINDEX;", tx);
            if ((!updating || legacy) && db.Value("SELECT name FROM sqlite_schema WHERE name='doc_search'", tx) != null)
                db.Exec("""
                    DELETE FROM doc_search;
                    INSERT INTO doc_search(rowid,heading,body,symbol) SELECT id,heading,body,symbol FROM doc_passage;
                    """, tx);
            id = VerifyIdentity(db, tx, spec);
            tx.Commit();
        }
        if (provision)
        {
            using var store = new DataStore(folder, spec.Owner, null, static db => new NekoSession(db), spec, false);
            using var _ = store.OpenBuffers();
        }
        if (legacy) BindBuffers(folder, spec, id);
        VerifyManaged(folder, spec);
    }
}
