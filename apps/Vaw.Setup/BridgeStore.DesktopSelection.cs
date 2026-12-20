using System.IO;
using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

internal sealed partial class BridgeStore
{
    // A Desktop invitation records the conversation URL with a generated chat
    // UUID. A launch or a manual join can instead use the native session UUID.
    internal bool DesktopAvailable(string conversation, Guid session, Guid cliSession, string? currentPair)
    {
        if (!File.Exists(Database)) return false;
        using var db = Open();
        using var tx = db.BeginTransaction(deferred: true);
        var matches = DesktopBindings(db, tx, conversation, session, cliSession);
        return currentPair is null ? matches.Count == 0 : matches.Count == 1 && matches[0] == currentPair;
    }

    private static List<string> DesktopBindings(SqliteConnection db, SqliteTransaction tx,
        string conversation, Guid session, Guid cliSession)
    {
        bool links = HasDesktopTables(db, tx);
        bool native = HasTable(db, tx, "native_claude_launch");
        using var query = Sql(db, tx, $"""
            SELECT p.id FROM pairing p
            LEFT JOIN member m ON m.pair=p.id AND m.role='claude'
            {(links ? "LEFT JOIN desktop_link d ON d.pair=p.id" : "")}
            {(native ? "LEFT JOIN native_claude_launch n ON n.pair=p.id" : "")}
            WHERE p.enabled=1
                AND (m.chat COLLATE NOCASE IN ($session,$cli)
                    {(native ? "OR n.desktop_id COLLATE NOCASE IN ($session,$cli) OR n.cli_id COLLATE NOCASE IN ($session,$cli)" : "")}
                    {(links ? "OR d.conversation=$url COLLATE NOCASE" : "")})
            """, ("$session", session.ToString()), ("$cli", cliSession.ToString()));
        if (links) query.Parameters.AddWithValue("$url", conversation);
        var matches = new List<string>();
        using (var rows = query.ExecuteReader())
            while (rows.Read()) matches.Add(rows.GetString(0));
        matches.RemoveAll(id => InvitationExpired(db, tx, id));
        return matches;
    }
}
