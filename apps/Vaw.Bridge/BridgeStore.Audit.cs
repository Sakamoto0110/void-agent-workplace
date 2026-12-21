using System.Globalization;
using System.IO;
using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

internal sealed partial class BridgeStore
{
    // Persistent triggers also cover other writers, including Setup. The
    // originating transaction owns the event and its permanent delivery ID.
    internal void PrepareLocalAudit(SqliteConnection db, string installation)
    {
        if (!MatchesAuditOwner(db, installation))
            throw new InvalidOperationException("The Bridge audit owner does not match the local store.");
        using var schema = Sql(db, null, """
            CREATE TABLE IF NOT EXISTS bridge_outbox(
                id TEXT PRIMARY KEY NOT NULL, installation TEXT NOT NULL, pair TEXT NOT NULL,
                action TEXT NOT NULL, time TEXT NOT NULL);
            CREATE TRIGGER IF NOT EXISTS audit_pair_created AFTER INSERT ON pairing BEGIN
                INSERT INTO bridge_outbox(id,installation,pair,action,time)
                    SELECT lower(hex(randomblob(16))),installation,NEW.id,'created',strftime('%Y-%m-%dT%H:%M:%fZ','now')
                    FROM bridge_identity;
            END;
            CREATE TRIGGER IF NOT EXISTS audit_pair_closed AFTER UPDATE OF enabled ON pairing
            WHEN OLD.enabled<>0 AND NEW.enabled=0 BEGIN
                INSERT INTO bridge_outbox(id,installation,pair,action,time)
                    SELECT lower(hex(randomblob(16))),installation,NEW.id,'closed',strftime('%Y-%m-%dT%H:%M:%fZ','now')
                    FROM bridge_identity;
            END;
            CREATE TRIGGER IF NOT EXISTS audit_member_joined AFTER INSERT ON member BEGIN
                INSERT INTO bridge_outbox(id,installation,pair,action,time)
                    SELECT lower(hex(randomblob(16))),installation,NEW.pair,'joined',strftime('%Y-%m-%dT%H:%M:%fZ','now')
                    FROM bridge_identity;
            END;
            """);
        schema.ExecuteNonQuery();
        if (HasTable(db, null, "pairing_removal")) ConfigureRemovalAudit(db, null);
    }

    internal static void ConfigureRemovalAudit(SqliteConnection db, SqliteTransaction? tx)
    {
        using var schema = Sql(db, tx, """
            CREATE TABLE IF NOT EXISTS pairing_removal(
                pair TEXT PRIMARY KEY, title TEXT, reason TEXT NOT NULL, removed_at TEXT NOT NULL, deleted_at TEXT);
            """);
        schema.ExecuteNonQuery();
        // Setup also opens RC1 stores before any installation has migrated.
        if (!HasTable(db, tx, "bridge_identity")) return;
        using var trigger = Sql(db, tx, """
            CREATE TRIGGER IF NOT EXISTS audit_pair_removed AFTER INSERT ON pairing_removal BEGIN
                INSERT INTO bridge_outbox(id,installation,pair,action,time)
                    SELECT lower(hex(randomblob(16))),installation,NEW.pair,'removed',strftime('%Y-%m-%dT%H:%M:%fZ','now')
                    FROM bridge_identity;
            END;
            """);
        trigger.ExecuteNonQuery();
    }

    internal static void EnqueueUninstallAudit(SqliteConnection db, SqliteTransaction tx)
    {
        using var command = Sql(db, tx, """
            INSERT INTO bridge_outbox(id,installation,pair,action,time)
                SELECT 'uninstall:'||installation,installation,'','uninstalled',strftime('%Y-%m-%dT%H:%M:%fZ','now')
                FROM bridge_identity WHERE true ON CONFLICT(id) DO NOTHING;
            """);
        command.ExecuteNonQuery();
    }

    private bool MatchesAuditOwner(SqliteConnection db, string installation)
    {
        if (!Guid.TryParseExact(installation, "D", out var id) || id == Guid.Empty) return false;
        VerifyLocalIdentity(db, null);
        using var check = Sql(db, null,
            "SELECT count(*)=1 AND min(installation)=$owner FROM bridge_identity", ("$owner", installation));
        return check.ExecuteScalar() is 1L;
    }

    private static bool AuditUnavailable(Exception error) =>
        error is SqliteException or IOException or UnauthorizedAccessException or InvalidOperationException
            or ArgumentException or InvalidCastException or FormatException or NotSupportedException;

    // Called while the shared maintenance lease still covers this operation.
    // Never reopen through Open(), which would register another disposal hook.
    internal void FlushAfterClose(string database, string installation)
    {
        try
        {
            CheckStoragePath(database);
            using var db = new SqliteConnection(new SqliteConnectionStringBuilder
            {
                DataSource = database, Mode = SqliteOpenMode.ReadWrite, Pooling = false, DefaultTimeout = 1
            }.ToString());
            db.Open();
            FlushLocalAudit(db, installation);
        }
        catch (Exception error) when (AuditUnavailable(error)) { /* Retry on the next local operation. */ }
    }

    private sealed record AuditEvent(string Id, string Pair, string Action, string Time)
    {
        public bool ValidFor(string installation)
        {
            if (!DateTime.TryParseExact(Time, "yyyy-MM-dd'T'HH:mm:ss.fff'Z'",
                    CultureInfo.InvariantCulture, DateTimeStyles.None, out _)) return false;
            if (Action == "uninstalled") return Id == "uninstall:" + installation && Pair == "";
            return Action is "created" or "closed" or "joined" or "removed" &&
                Id.Length == 32 && Guid.TryParseExact(Id, "N", out _) &&
                Pair.Length == 32 && Guid.TryParseExact(Pair, "N", out _);
        }
    }

    internal bool FlushLocalAudit(SqliteConnection db, string installation)
    {
        try
        {
            if (!MatchesAuditOwner(db, installation)) return false;
            while (true)
            {
                var batch = new List<AuditEvent>();
                using (var query = Sql(db, null, """
                    SELECT id,installation,pair,action,time FROM bridge_outbox ORDER BY rowid LIMIT 128
                    """))
                using (var rows = query.ExecuteReader())
                {
                    while (rows.Read())
                    {
                        var item = new AuditEvent(rows.GetString(0), rows.GetString(2), rows.GetString(3), rows.GetString(4));
                        // Never forward arbitrary local strings or another owner's records.
                        if (rows.GetString(1) != installation || !item.ValidFor(installation)) return false;
                        batch.Add(item);
                    }
                }
                if (batch.Count == 0) return true;

                // No local transaction or reader while accessing the global store.
                // A crash after that commit replays exactly the same IDs.
                DeliverAudit(installation, batch);
                using var tx = db.BeginTransaction();
                foreach (var item in batch)
                {
                    using var ack = Sql(db, tx, "DELETE FROM bridge_outbox WHERE id=$id AND installation=$owner",
                        ("$id", item.Id), ("$owner", installation));
                    ack.ExecuteNonQuery();
                }
                tx.Commit();
            }
        }
        catch (Exception error) when (AuditUnavailable(error)) { return false; }
    }

    private void DeliverAudit(string installation, List<AuditEvent> batch)
    {
        bool integrated = owner?.Integrated == true;
        string path = integrated ? Path.Combine(Runtime, "databases", "main.sqlite")
            : Path.Combine(Runtime, "mcp", "bridge-audit.sqlite");
        CheckStoragePath(path);
        if (integrated)
        {
            if (!StateExists(path)) throw MissingOwner();
        }
        else
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            CheckStoragePath(path);
        }
        using var audit = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = path, Pooling = false, DefaultTimeout = 1,
            Mode = integrated ? SqliteOpenMode.ReadWrite : SqliteOpenMode.ReadWriteCreate
        }.ToString());
        audit.Open();
        using var tx = audit.BeginTransaction();
        if (integrated)
        {
            VerifyInstance(audit, tx, null);
            // Keep undeliverable events in the local outbox, including while
            // a registration change awaits a reviewed router update.
            using var route = Sql(audit, tx, """
                SELECT 1 FROM installation_routes
                WHERE id=$scope AND kind=$kind AND governance_id=$governance AND parent_id IS NULL
                  AND NOT EXISTS (
                    SELECT 1 FROM sqlite_schema WHERE type IN ('view','trigger') OR
                      (type='table' AND name NOT IN ('store_meta','ring_config','events','buffer_timeouts',
                        'installation_routes','logs','incident_codes','bridge_audit','instance_meta')))
                """, ("$scope", owner!.Scope), ("$kind", owner.Kind), ("$governance", owner.GovernanceId));
            if (installation != owner.InstallationId || route.ExecuteScalar() is not 1L) throw MissingOwner();
        }
        else
        {
            using var schema = Sql(audit, tx, """
                CREATE TABLE IF NOT EXISTS bridge_audit(
                    id TEXT PRIMARY KEY NOT NULL, installation TEXT NOT NULL, pair TEXT NOT NULL,
                    action TEXT NOT NULL, time TEXT NOT NULL);
                """);
            schema.ExecuteNonQuery();
        }
        foreach (var item in batch)
        {
            using var publish = Sql(audit, tx, """
                INSERT INTO bridge_audit(id,installation,pair,action,time) VALUES($id,$owner,$pair,$action,$time)
                    ON CONFLICT(id) DO NOTHING;
                SELECT 1 FROM bridge_audit WHERE id=$id AND installation=$owner AND pair=$pair
                    AND action=$action AND (time=$time OR action='uninstalled');
                """, ("$id", item.Id), ("$owner", installation), ("$pair", item.Pair),
                ("$action", item.Action), ("$time", item.Time));
            if (publish.ExecuteScalar() is not 1L)
                throw new InvalidOperationException("A different Bridge audit event already uses this ID.");
        }
        tx.Commit();
    }
}
