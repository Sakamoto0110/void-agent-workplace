using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public sealed partial class DataStore
{
    // Recreating the store restores its identity, never a prior grant. Setup
    // must explicitly enable the scope again. The Bridge host owns optional
    // feature tables, listener leases and transactional audit triggers.
    private static void InitializeBridge(SqliteConnection db, SqliteTransaction tx, InstanceDefinition spec)
    {
        if (spec.BridgeId == null) return;
        db.Exec("""
            CREATE TABLE bridge_identity(installation TEXT PRIMARY KEY, scope TEXT NOT NULL,
                kind TEXT NOT NULL, version INTEGER NOT NULL);
            INSERT INTO bridge_identity VALUES($p0,$p1,$p2,1);
            CREATE TABLE bridge_scope(scope TEXT,root TEXT,enabled INTEGER NOT NULL,PRIMARY KEY(scope,root));
            CREATE TABLE bridge_member(scope TEXT,root TEXT,project TEXT,enabled INTEGER NOT NULL,
                PRIMARY KEY(scope,root,project));
            CREATE TABLE pairing(id TEXT PRIMARY KEY,scope TEXT NOT NULL,scope_root TEXT NOT NULL,project TEXT NOT NULL,
                repository TEXT NOT NULL,invite_hash TEXT UNIQUE,invite_until TEXT NOT NULL,keep_text INTEGER NOT NULL,
                days INTEGER NOT NULL,enabled INTEGER NOT NULL DEFAULT 1);
            CREATE TABLE member(pair TEXT NOT NULL,role TEXT NOT NULL,chat TEXT NOT NULL,checkout TEXT NOT NULL,
                seen TEXT NOT NULL,PRIMARY KEY(pair,role));
            CREATE TABLE message(id TEXT PRIMARY KEY,pair TEXT NOT NULL,sender TEXT NOT NULL,queued TEXT NOT NULL,
                read_at TEXT,replied TEXT,collected TEXT,question TEXT,question_hash TEXT NOT NULL,answer TEXT,answer_hash TEXT);
            CREATE TABLE bridge_error(pair TEXT NOT NULL,time TEXT NOT NULL,role TEXT NOT NULL,
                operation TEXT NOT NULL,detail TEXT NOT NULL);
            CREATE INDEX message_pair ON message(pair,sender,replied);
            """, tx, spec.BridgeId, spec.Id, spec.Kind);
    }

    internal static void VerifyBridge(SqliteConnection db, InstanceDefinition spec)
    {
        if (spec.BridgeId == null) return;
        // A workspace also retains its members' switches, including explicit
        // denials. Migration partitions those rows by registered path. Only
        // pairings and the installation itself must carry the owner's scope.
        if (db.Value("""
                SELECT 1 FROM bridge_identity
                WHERE installation=$p0 AND scope=$p1 AND kind=$p2 AND version=1
                  AND (SELECT count(*) FROM bridge_identity)=1
                  AND (SELECT count(*) FROM sqlite_schema WHERE type='table' AND
                    name IN ('bridge_identity','bridge_scope','bridge_member','pairing','member','message','bridge_error'))=7
                  AND EXISTS(SELECT 1 FROM sqlite_schema WHERE type='index' AND name='message_pair' AND tbl_name='message')
                  AND NOT EXISTS(SELECT 1 FROM pairing WHERE scope IS NOT $p1)
                """, null, spec.BridgeId, spec.Id, spec.Kind) != "1")
            throw new InvalidDataException("Unexpected Bridge identity or incomplete local storage.");
        db.Exec("""
            SELECT scope,root,enabled FROM bridge_scope LIMIT 0;
            SELECT scope,root,project,enabled FROM bridge_member LIMIT 0;
            SELECT id,scope,scope_root,project,repository,invite_hash,invite_until,keep_text,days,enabled FROM pairing LIMIT 0;
            SELECT pair,role,chat,checkout,seen FROM member LIMIT 0;
            SELECT id,pair,sender,queued,read_at,replied,collected,question,question_hash,answer,answer_hash FROM message LIMIT 0;
            SELECT pair,time,role,operation,detail FROM bridge_error LIMIT 0;
            """);
    }
}
