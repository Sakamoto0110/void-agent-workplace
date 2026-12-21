using Microsoft.Data.Sqlite;

namespace Vaw.Data;

internal static class StorageSchema
{
    // Reuse the caller's transaction. Check ownership before invoking this migration.
    internal static void Upgrade(SqliteConnection db, SqliteTransaction tx)
    {
        if (db.Value("PRAGMA user_version", tx) == "1")
        {
            db.Exec("""
                ALTER TABLE logs ADD COLUMN component TEXT NOT NULL DEFAULT 'legacy';
                CREATE INDEX events_age ON events(processed_at,id) WHERE kind='log';
                CREATE TABLE quarantined_envelopes(
                    digest TEXT PRIMARY KEY, payload TEXT NOT NULL CHECK(json_valid(payload)),
                    received_at INTEGER NOT NULL, version INTEGER NOT NULL) STRICT;
                CREATE TABLE operation_sources(
                    event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                    source TEXT NOT NULL, revision TEXT NOT NULL) STRICT;
                CREATE TABLE validation_observations(
                    event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                    attempt TEXT NOT NULL, phase TEXT NOT NULL, result TEXT NOT NULL,
                    evidence TEXT NOT NULL) STRICT;
                CREATE INDEX observation_attempt ON validation_observations(installation,attempt);
                CREATE TABLE release_decisions(
                    event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                    attempt TEXT NOT NULL, revision TEXT NOT NULL, verdict TEXT NOT NULL,
                    evidence TEXT NOT NULL) STRICT;
                CREATE INDEX decision_attempt ON release_decisions(installation,attempt,revision);
                CREATE VIEW validation_timeline AS
                    SELECT o.event_id, o.installation, o.attempt, o.phase, o.result, o.evidence,
                           a.plan, a.revision, a.outcome
                    FROM validation_observations o LEFT JOIN validation_attempts a
                        ON o.installation=a.installation AND o.attempt=a.event_id
                    UNION ALL
                    SELECT d.event_id, d.installation, d.attempt, 'decision', d.verdict, d.evidence,
                           a.plan, d.revision, a.outcome
                    FROM release_decisions d LEFT JOIN validation_attempts a
                        ON d.installation=a.installation AND d.attempt=a.event_id AND d.revision=a.revision;
                PRAGMA user_version=2;
                """, tx);
        }
        Verify(db, tx, 2);
    }

    internal static void Verify(SqliteConnection db, SqliteTransaction? tx, int schema)
    {
        if (schema is not (1 or 2)) throw new InvalidDataException("Unsupported main schema.");
        // Preparing these statements also catches an incomplete predecessor. Never
        // replace missing historical tables with fresh empty ones during upgrade.
        db.Exec("""
            SELECT installation,operation,digest,outcome,processed_at FROM events LIMIT 0;
            SELECT payload,cancelled_at FROM buffer_timeouts LIMIT 0;
            SELECT slots,max_items,max_bytes,max_age FROM ring_config LIMIT 0;
            SELECT event_id,code,severity,duration_ms FROM logs LIMIT 0;
            SELECT revision FROM projects LIMIT 0;
            SELECT chat_ref FROM bridge_summary LIMIT 0;
            SELECT generation FROM definitions LIMIT 0;
            SELECT source_state FROM catalog_current LIMIT 0;
            SELECT fault_schedule,observed_fault FROM validation_history LIMIT 0;
            SELECT level,sample,revision FROM telemetry LIMIT 0;
            """, tx);
        if (schema == 2) db.Exec("""
            SELECT component FROM logs LIMIT 0;
            SELECT plan,phase,evidence FROM validation_timeline LIMIT 0;
            SELECT event_id,source,revision FROM operation_sources LIMIT 0;
            SELECT digest,payload,received_at,version FROM quarantined_envelopes LIMIT 0;
            """, tx);
    }
}
