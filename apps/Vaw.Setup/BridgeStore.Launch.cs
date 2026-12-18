using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

internal sealed record PairedChatResult(string PairId, Guid CodexThread, Guid ClaudeSession,
    string Title, string CodexRoot, string ClaudeRoot);

internal sealed partial class BridgeStore
{
    // A model's acknowledgement is insufficient. Match the actual MCP joins to
    // the two sessions we just created, including their distinct Git roots.
    internal void CheckFirstJoin(string scope, string root, string pair, Guid thread, string checkout)
    {
        using var db = Open();
        using var command = Sql(db, null, """
            SELECT m.checkout FROM pairing p JOIN member m ON m.pair=p.id
            WHERE p.scope=$scope AND p.scope_root=$root COLLATE NOCASE AND p.id=$pair
                AND p.enabled=1 AND m.role='codex' AND m.chat=$thread
            """, ("$scope",scope), ("$root",root), ("$pair",pair), ("$thread",thread.ToString()));
        if (!PathComparer.Equals(command.ExecuteScalar() as string, checkout))
            throw new InvalidOperationException("Codex did not connect from its selected repository. Claude was not started.");
    }

    internal void ConfirmLaunch(string scope, string root, IReadOnlyList<string> projects, PairedChatResult launch)
    {
        using var db = Open();
        PairTarget Select(SqliteTransaction? tx)
        {
            using var command = Sql(db, tx, """
                SELECT p.project,p.repository,c.checkout,a.checkout FROM pairing p
                JOIN member c ON c.pair=p.id AND c.role='codex'
                JOIN member a ON a.pair=p.id AND a.role='claude'
                WHERE p.scope=$scope AND p.scope_root=$root COLLATE NOCASE AND p.id=$pair
                    AND p.enabled=1 AND c.chat=$thread AND a.chat=$session
                """, ("$scope",scope), ("$root",root), ("$pair",launch.PairId),
                ("$thread",launch.CodexThread.ToString()), ("$session",launch.ClaudeSession.ToString()));
            using var row = command.ExecuteReader();
            if (!row.Read() || !PathComparer.Equals(row.GetString(2), launch.CodexRoot) ||
                !PathComparer.Equals(row.GetString(3), launch.ClaudeRoot))
                throw new InvalidOperationException("The two chats did not confirm this pairing from their selected repositories.");
            return new(launch.PairId, scope, root, row.GetString(0), row.GetString(1));
        }
        using var tx = BeginAuthorized(db, Select, out var target);
        if (!projects.ToHashSet(PathComparer).SetEquals(Routes(db, tx, target).Select(route => route.Project)))
            throw new InvalidOperationException("The selected repositories changed during pairing.");
        using var save = Sql(db, tx, """
            CREATE TABLE IF NOT EXISTS paired_launch(
                pair TEXT PRIMARY KEY, title TEXT NOT NULL, codex TEXT NOT NULL, claude TEXT NOT NULL,
                codex_root TEXT NOT NULL, claude_root TEXT NOT NULL);
            INSERT INTO paired_launch(pair,title,codex,claude,codex_root,claude_root)
                VALUES($pair,$title,$codex,$claude,$codexRoot,$claudeRoot);
            UPDATE pairing SET invite_hash=NULL WHERE id=$pair;
            """, ("$pair",launch.PairId), ("$title",launch.Title), ("$codex",launch.CodexThread.ToString()),
            ("$claude",launch.ClaudeSession.ToString()), ("$codexRoot",launch.CodexRoot), ("$claudeRoot",launch.ClaudeRoot));
        save.ExecuteNonQuery();
        tx.Commit();
    }

    internal Dictionary<string, PairedChatResult> LaunchedChats(IReadOnlyList<Pairing> pairs)
    {
        var result = new Dictionary<string, PairedChatResult>();
        if (pairs.Count == 0) return result;
        using var db = Open();
        using var exists = Sql(db, null, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='paired_launch'");
        if (exists.ExecuteScalar() is null) return result;
        using var query = Sql(db, null, """
            SELECT title,codex,claude,codex_root,claude_root FROM paired_launch WHERE pair=$pair
            """);
        var id = query.Parameters.Add("$pair", SqliteType.Text);
        foreach (var pair in pairs.Where(p => p.Enabled && p.Codex != null && p.Claude != null))
        {
            id.Value = pair.Id;
            using var row = query.ExecuteReader();
            if (row.Read() && row.GetString(1) == pair.Codex && row.GetString(2) == pair.Claude &&
                Guid.TryParse(pair.Codex, out var codex) && Guid.TryParse(pair.Claude, out var claude) &&
                pair.Projects.Contains(row.GetString(3), PathComparer) && pair.Projects.Contains(row.GetString(4), PathComparer))
                result.Add(pair.Id, new(pair.Id, codex, claude, row.GetString(0), row.GetString(3), row.GetString(4)));
        }
        return result;
    }
}
