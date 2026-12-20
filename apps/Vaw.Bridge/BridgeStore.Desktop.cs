using System.IO;
using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

internal sealed record DesktopLink(string Conversation, Guid Chat);

internal sealed partial class BridgeStore
{
    // The existing two-role wire format already routes a Codex-side request only to Claude.
    // The separate receipt identifies Setup as the author and lets Setup collect its own ACK.
    public Guid QueueDesktopProbe(string scope, string root, string pair, DesktopLink? newLink = null) =>
        QueueDesktopProbeCore(scope, root, pair, newLink, null, CancellationToken.None);

    private Guid QueueDesktopProbeCore(string scope, string root, string pair, DesktopLink? newLink,
        Action<SqliteConnection, SqliteTransaction>? revalidate, CancellationToken token)
    {
        using var db = Open();
        string? claude = null;
        PairTarget ProbeTarget(SqliteTransaction? tx)
        {
            using (var query = Sql(db, tx, """
                SELECT p.project,p.invite_until,m.chat,p.repository FROM pairing p
                LEFT JOIN member m ON m.pair=p.id AND m.role='claude'
                WHERE p.scope=$scope AND p.scope_root=$root COLLATE NOCASE AND p.id=$pair AND p.enabled=1
                """, ("$scope",scope), ("$root",root), ("$pair",pair)))
            using (var record = query.ExecuteReader())
            {
                if (!record.Read()) throw new InvalidOperationException("Choose an active pairing for this installation.");
                string project = record.GetString(0);
                claude = GetText(record, 2);
                if (newLink is not null && (claude is not null || string.CompareOrdinal(record.GetString(1), Now()) < 0))
                    throw new InvalidOperationException("The desktop link requires a fresh invitation.");
                if (newLink is null && claude is null)
                    throw new InvalidOperationException("Wait for the Claude chat to join before sending another ping.");
                return new(pair, scope, root, project, record.GetString(3));
            }
        }
        using var tx = BeginAuthorized(db, ProbeTarget, out _, token);
        CheckLifecycle(db, tx, pair);
        revalidate?.Invoke(db, tx);
        token.ThrowIfCancellationRequested();

        using (var schema = Sql(db, tx, """
            CREATE TABLE IF NOT EXISTS desktop_link(pair TEXT PRIMARY KEY, conversation TEXT NOT NULL, chat TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS desktop_probe(request TEXT PRIMARY KEY, pair TEXT NOT NULL, result TEXT);
            CREATE INDEX IF NOT EXISTS desktop_probe_pair ON desktop_probe(pair);
            """))
            schema.ExecuteNonQuery();

        DesktopLink? link = ReadDesktopLink(db, tx, pair);
        if (link is not null && claude is not null && claude != link.Chat.ToString())
            throw new InvalidOperationException("This pairing joined a different Claude chat.");
        if (newLink is not null)
        {
            if (link is not null || newLink.Chat == Guid.Empty)
                throw new InvalidOperationException("The desktop chat is already assigned or its identity is invalid.");
            using var save = Sql(db, tx, "INSERT INTO desktop_link(pair,conversation,chat) VALUES($pair,$conversation,$chat)",
                ("$pair",pair), ("$conversation",newLink.Conversation), ("$chat",newLink.Chat.ToString()));
            save.ExecuteNonQuery();
        }

        using (var pending = Sql(db, tx, """
            SELECT d.request FROM desktop_probe d JOIN message m ON m.id=d.request
            WHERE d.pair=$pair AND m.replied IS NULL ORDER BY m.rowid LIMIT 1
            """, ("$pair",pair)))
        {
            if (pending.ExecuteScalar() is string existing)
            {
                tx.Commit();
                return Guid.Parse(existing);
            }
        }

        Guid request = Guid.NewGuid();
        string text = $"VAW Setup ping {request}. Reply with exactly ACK using bridge_reply.";
        using var add = Sql(db, tx, """
            INSERT INTO message(id,pair,sender,queued,question,question_hash) VALUES($request,$pair,'codex',$now,$body,$digest);
            INSERT INTO desktop_probe(request,pair) VALUES($request,$pair);
            """, ("$request",request.ToString()), ("$pair",pair), ("$now",Now()), ("$body",text), ("$digest",Hash(text)));
        add.ExecuteNonQuery();
        token.ThrowIfCancellationRequested();
        tx.Commit();
        return request;
    }

    public DesktopLink? GetDesktopLink(string scope, string pair)
    {
        if (!File.Exists(Database)) return null;
        using var db = Open();
        if (!HasDesktopTables(db)) return null;
        using var query = Sql(db, null, """
            SELECT d.conversation,d.chat FROM desktop_link d JOIN pairing p ON p.id=d.pair WHERE p.scope=$scope AND p.id=$pair
            """, ("$scope",scope), ("$pair",pair));
        using var record = query.ExecuteReader();
        return record.Read() ? new(record.GetString(0), Guid.Parse(record.GetString(1))) : null;
    }

    public void CollectDesktopReplies(string scope, string pair, CancellationToken token = default)
    {
        if (!File.Exists(Database)) return;
        using var db = Open();
        if (!HasDesktopTables(db)) return;
        using (var ready = Sql(db, null, """
            SELECT 1 FROM desktop_probe d JOIN message m ON m.id=d.request JOIN pairing p ON p.id=m.pair
            WHERE p.scope=$scope AND p.id=$pair AND p.enabled=1 AND d.result IS NULL AND m.replied IS NOT NULL LIMIT 1
            """, ("$scope",scope), ("$pair",pair)))
        {
            if (ready.ExecuteScalar() is null) return;
        }
        PairTarget Select(SqliteTransaction? transaction)
        {
            using var command = Sql(db, transaction, """
                SELECT scope_root,project,repository FROM pairing WHERE id=$pair AND scope=$scope AND enabled=1
                """, ("$scope",scope), ("$pair",pair));
            using var row = command.ExecuteReader();
            if (!row.Read()) throw new InvalidOperationException("This pairing has ended.");
            return new(pair, scope, row.GetString(0), row.GetString(1), row.GetString(2));
        }
        using var tx = BeginAuthorized(db, Select, out _, token);
        CheckLifecycle(db, tx, pair);
        using var collect = Sql(db, tx, """
            UPDATE desktop_probe SET result=(
                SELECT CASE WHEN trim(m.answer)='ACK' THEN 'ack' ELSE 'unexpected' END FROM message m WHERE m.id=desktop_probe.request
            )
            WHERE pair=$pair AND result IS NULL
                AND EXISTS(SELECT 1 FROM pairing p WHERE p.id=$pair AND p.scope=$scope)
                AND EXISTS(SELECT 1 FROM message m WHERE m.id=desktop_probe.request AND m.replied IS NOT NULL);
            UPDATE message SET collected=$now WHERE pair=$pair AND collected IS NULL AND id IN (
                SELECT d.request FROM desktop_probe d JOIN pairing p ON p.id=d.pair
                WHERE p.id=$pair AND p.scope=$scope AND d.result IS NOT NULL
            );
            """, ("$scope",scope), ("$pair",pair), ("$now",Now()));
        collect.ExecuteNonQuery();
        token.ThrowIfCancellationRequested();
        tx.Commit();
    }

    private static DesktopLink? ReadDesktopLink(SqliteConnection db, SqliteTransaction tx, string pair)
    {
        if (!HasDesktopTables(db, tx)) return null;
        using var query = Sql(db, tx, "SELECT conversation,chat FROM desktop_link WHERE pair=$pair", ("$pair",pair));
        using var record = query.ExecuteReader();
        return record.Read() ? new(record.GetString(0), Guid.Parse(record.GetString(1))) : null;
    }

    private static bool HasDesktopTables(SqliteConnection db, SqliteTransaction? tx = null)
    {
        using var query = Sql(db, tx, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='desktop_link'");
        return query.ExecuteScalar() is not null;
    }
}
