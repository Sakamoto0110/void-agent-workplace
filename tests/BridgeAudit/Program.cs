using Microsoft.Data.Sqlite;
using Vaw.Bridge;

// Run with an isolated --artifacts-path. All fixtures stay with this build.
string fixture = Path.Combine(AppContext.BaseDirectory, "audit-" + Guid.NewGuid().ToString("N"));
string runtime = Path.Combine(fixture, "runtime");
string owner = Guid.NewGuid().ToString();
string pair = Guid.NewGuid().ToString("N");
string database = Path.Combine(fixture, "owner", ".governance", "mcp", "bridge.sqlite");
string audit = Path.Combine(runtime, "mcp", "bridge-audit.sqlite");
Directory.CreateDirectory(Path.GetDirectoryName(database)!);
Directory.CreateDirectory(Path.GetDirectoryName(audit)!);
var store = new BridgeStore(runtime);

using (var legacy = Open(":memory:", SqliteOpenMode.ReadWriteCreate))
using (var tx = legacy.BeginTransaction())
{
    BridgeStore.ConfigureRemovalAudit(legacy, tx);
    Run(legacy, "INSERT INTO pairing_removal VALUES('retained','title','manual','now',NULL)", tx);
    tx.Commit();
    Require(Scalar(legacy, "SELECT count(*) FROM pairing_removal") == "1", "RC1 removal");
}

using (var local = Open(database, SqliteOpenMode.ReadWriteCreate))
{
    Run(local, $"""
        CREATE TABLE bridge_identity(installation TEXT PRIMARY KEY, scope TEXT, kind TEXT, version INTEGER);
        INSERT INTO bridge_identity VALUES('{owner}','test','workspace',1);
        CREATE TABLE pairing(id TEXT PRIMARY KEY, enabled INTEGER DEFAULT 1, invite_hash TEXT);
        CREATE TABLE member(pair TEXT,role TEXT,chat TEXT,PRIMARY KEY(pair,role));
        """);
    store.PrepareLocalAudit(local, owner);
    Run(local, $"""
        BEGIN;
        INSERT INTO pairing(id) VALUES('{pair}');
        ROLLBACK;
        """);
    Require(Scalar(local, "SELECT count(*) FROM bridge_outbox") == "0", "rolled-back event");
}

// A second writer has no per-connection hooks. The trigger must still fire.
using var db = Open(database);
Run(db, $"INSERT INTO pairing(id,invite_hash) VALUES('{pair}','private invitation')");
string id = Scalar(db, "SELECT id FROM bridge_outbox") ?? throw new InvalidOperationException("Missing event ID.");
File.WriteAllText(audit + "-journal", "orphan");
store.FlushAfterClose(database, owner);
Require(!File.Exists(audit) && Scalar(db, "SELECT id FROM bridge_outbox") == id, "unavailable sink");
File.Move(audit + "-journal", audit + ".orphan");
store.FlushAfterClose(database, Guid.NewGuid().ToString());
Require(!File.Exists(audit), "wrong owner");

// Interrupt the local acknowledgement after the durable global commit.
Run(db, """
    CREATE TRIGGER interrupt_ack BEFORE DELETE ON bridge_outbox BEGIN
        SELECT RAISE(ABORT,'interrupted acknowledgement');
    END;
    """);
Require(!store.FlushLocalAudit(db, owner), "acknowledgement interruption");
using var global = Open(audit);
Require(Scalar(global, "SELECT id FROM bridge_audit") == id, "global commit before acknowledgement");
Require(Scalar(db, "SELECT id FROM bridge_outbox") == id, "stable retry ID");
Run(db, "DROP TRIGGER interrupt_ack");
store.FlushAfterClose(database, owner);
Require(Scalar(db, "SELECT count(*) FROM bridge_outbox") == "0", "acknowledged retry");
Require(Scalar(global, "SELECT count(*) FROM bridge_audit") == "1", "duplicate after retry");

using (var lockGlobal = global.BeginTransaction())
{
    Run(db, $"INSERT INTO member VALUES('{pair}','codex','private chat')");
    Require(!store.FlushLocalAudit(db, owner), "busy sink");
    Run(db, $"""
        INSERT INTO member VALUES('{pair}','codex','private chat') ON CONFLICT(pair,role) DO UPDATE SET chat=excluded.chat;
        UPDATE pairing SET enabled=0;
        UPDATE pairing SET enabled=0;
        """);
    Require(Scalar(db, "SELECT count(*) FROM bridge_outbox") == "2", "local traffic while global is busy");
}
using (var tx = db.BeginTransaction())
{
    BridgeStore.ConfigureRemovalAudit(db, tx);
    Run(db, $"INSERT INTO pairing_removal VALUES('{pair}','private title','private reason','now',NULL)", tx);
    tx.Commit();
}
store.PrepareLocalAudit(db, owner);
Require(store.FlushLocalAudit(db, owner), "lifecycle delivery");
Require(Scalar(global, "SELECT group_concat(action) FROM (SELECT action FROM bridge_audit ORDER BY rowid)") ==
    "created,joined,closed,removed", "lifecycle actions");
Require(Scalar(global, "SELECT group_concat(name) FROM pragma_table_info('bridge_audit')") ==
    "id,installation,pair,action,time", "global projection");
Require(Scalar(global, $"SELECT count(*) FROM bridge_audit WHERE pair='{pair}' AND installation='{owner}'") == "4",
    "owner and pair identifiers");
for (int i = 0; i < 2; i++)
{
    using var tx = db.BeginTransaction();
    BridgeStore.EnqueueUninstallAudit(db, tx);
    tx.Commit();
    Require(store.FlushLocalAudit(db, owner), "uninstall delivery");
}
Require(Scalar(global, "SELECT count(*) FROM bridge_audit WHERE action='uninstalled' AND pair=''") == "1",
    "repeat uninstall");
Run(db, $"""
    INSERT INTO bridge_outbox VALUES('{Guid.NewGuid():N}','{owner}','{pair}','private text',strftime('%Y-%m-%dT%H:%M:%fZ','now'));
    """);
Require(!store.FlushLocalAudit(db, owner) && Scalar(global, "SELECT count(*) FROM bridge_audit") == "5",
    "invalid payload quarantine");
Console.WriteLine("Bridge audit passed. Rollback, retry, isolation, projection and uninstall verified.");

static SqliteConnection Open(string path, SqliteOpenMode mode = SqliteOpenMode.ReadWrite)
{
    var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = path, Mode = mode, Pooling = false }.ToString());
    db.Open();
    return db;
}

static void Run(SqliteConnection db, string sql, SqliteTransaction? tx = null)
{
    using var command = db.CreateCommand();
    command.Transaction = tx;
    command.CommandText = sql;
    command.ExecuteNonQuery();
}

static string? Scalar(SqliteConnection db, string sql)
{
    using var command = db.CreateCommand();
    command.CommandText = sql;
    return command.ExecuteScalar()?.ToString();
}

static void Require(bool passed, string operation)
{
    if (!passed) throw new InvalidOperationException("Audit test failed for " + operation);
}
