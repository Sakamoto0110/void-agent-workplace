using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

internal sealed record PairedChatResult(string PairId, Guid CodexThread, Guid ClaudeSession,
    string Title, string CodexRoot, string ClaudeRoot);

internal sealed partial class BridgeStore
{
    // A launcher can disappear without running its exception handler. Make its
    // invitation distinguishable from a manual one before either chat can join.
    // The server blocks message traffic until ConfirmLaunch commits both joins.
    internal Task<Invitation> LaunchInvitationAsync(string scope, string root, string[] projects,
        bool keepText, int days, CancellationToken token) =>
        CreateInvitationAsync(scope, root, projects, keepText, days, (db, tx, pair) =>
        {
            token.ThrowIfCancellationRequested();
            using var mark = Sql(db, tx, """
                CREATE TABLE IF NOT EXISTS pending_launch(pair TEXT PRIMARY KEY);
                INSERT INTO pending_launch(pair) VALUES($pair);
                """, ("$pair", pair));
            mark.ExecuteNonQuery();
        }, token);

    // A model's acknowledgement is insufficient. Match the actual MCP joins to
    // the two sessions we just created, including their distinct Git roots.
    internal void CheckFirstJoin(string scope, string root, string pair, Guid thread, string checkout, CancellationToken token)
    {
        using var db = Open();
        PairTarget Select(SqliteTransaction? tx)
        {
            using var command = Sql(db, tx, """
                SELECT p.project,p.repository,m.checkout FROM pairing p
                JOIN pending_launch l ON l.pair=p.id JOIN member m ON m.pair=p.id
                WHERE p.scope=$scope AND p.scope_root=$root COLLATE NOCASE AND p.id=$pair
                    AND p.enabled=1 AND p.invite_until>$now AND m.role='codex' AND m.chat=$thread
                    AND NOT EXISTS (SELECT 1 FROM member WHERE pair=p.id AND role='claude')
                """, ("$scope",scope), ("$root",root), ("$pair",pair), ("$thread",thread.ToString()), ("$now",Now()));
            using var row = command.ExecuteReader();
            if (!row.Read() || !PathComparer.Equals(row.GetString(2), checkout))
                throw new InvalidOperationException("Codex did not connect from its selected repository. Claude was not started.");
            return new(pair, scope, root, row.GetString(0), row.GetString(1));
        }
        // Recheck every selected repository before starting another paid turn.
        using var grant = BeginAuthorized(db, Select, out _, token);
    }

    private PairTarget LaunchTarget(SqliteConnection db, SqliteTransaction? tx, string scope, string root,
        PairedChatResult launch, bool starting)
    {
        // Check the saved session IDs and both starting checkouts again on
        // reopen. A selection made before a client check may already be stale.
        const string pending = "JOIN pending_launch l ON l.pair=p.id AND p.invite_until>$now";
        const string saved = """
            JOIN paired_launch l ON l.pair=p.id AND l.codex=c.chat AND l.claude=a.chat
                AND l.title=$title AND l.codex_root=c.checkout COLLATE NOCASE AND l.claude_root=a.checkout COLLATE NOCASE
            """;
        using var command = Sql(db, tx, $"""
            SELECT p.project,p.repository,c.checkout,a.checkout FROM pairing p
            JOIN member c ON c.pair=p.id AND c.role='codex'
            JOIN member a ON a.pair=p.id AND a.role='claude'
            {(starting ? pending : saved)}
            WHERE p.scope=$scope AND p.scope_root=$root COLLATE NOCASE AND p.id=$pair
                AND p.enabled=1 AND c.chat=$thread AND a.chat=$session
            """, ("$scope",scope), ("$root",root), ("$pair",launch.PairId),
            ("$thread",launch.CodexThread.ToString()), ("$session",launch.ClaudeSession.ToString()),
            starting ? ("$now", Now()) : ("$title", launch.Title));
        using var row = command.ExecuteReader();
        if (!row.Read() || !PathComparer.Equals(row.GetString(2), launch.CodexRoot) ||
            !PathComparer.Equals(row.GetString(3), launch.ClaudeRoot))
            throw new InvalidOperationException("The selected chats, repositories or pairing changed. Refresh Bridge.");
        return new(launch.PairId, scope, root, row.GetString(0), row.GetString(1));
    }

    internal void ConfirmLaunch(string scope, string root, IReadOnlyList<string> projects, PairedChatResult launch,
        CancellationToken token)
    {
        using var db = Open();
        using var tx = BeginAuthorized(db, t => LaunchTarget(db, t, scope, root, launch, starting: true), out var target, token);
        if (!projects.ToHashSet(PathComparer).SetEquals(Routes(db, tx, target).Select(route => route.Project)))
            throw new InvalidOperationException("The selected repositories changed during pairing.");
        using var save = Sql(db, tx, """
            CREATE TABLE IF NOT EXISTS paired_launch(
                pair TEXT PRIMARY KEY, title TEXT NOT NULL, codex TEXT NOT NULL, claude TEXT NOT NULL,
                codex_root TEXT NOT NULL, claude_root TEXT NOT NULL);
            INSERT INTO paired_launch(pair,title,codex,claude,codex_root,claude_root)
                VALUES($pair,$title,$codex,$claude,$codexRoot,$claudeRoot);
            UPDATE pairing SET invite_hash=NULL WHERE id=$pair;
            DELETE FROM pending_launch WHERE pair=$pair;
            """, ("$pair",launch.PairId), ("$title",launch.Title), ("$codex",launch.CodexThread.ToString()),
            ("$claude",launch.ClaudeSession.ToString()), ("$codexRoot",launch.CodexRoot), ("$claudeRoot",launch.ClaudeRoot));
        save.ExecuteNonQuery();
        token.ThrowIfCancellationRequested();
        tx.Commit();
    }

    internal string[] CheckReopen(string scope, string root, PairedChatResult launch, CancellationToken token)
    {
        using var db = Open();
        using var tx = BeginAuthorized(db, t => LaunchTarget(db, t, scope, root, launch, starting: false), out var target, token);
        var allowed = Routes(db, tx, target).Select(route => route.Project).ToHashSet(PathComparer);
        if (!allowed.Contains(launch.CodexRoot) || !allowed.Contains(launch.ClaudeRoot))
            throw new InvalidOperationException("The saved repositories no longer belong to this pairing.");
        return allowed.ToArray();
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
                PathComparer.Equals(pair.CodexCheckout, row.GetString(3)) && PathComparer.Equals(pair.ClaudeCheckout, row.GetString(4)) &&
                pair.Projects.Contains(row.GetString(3), PathComparer) && pair.Projects.Contains(row.GetString(4), PathComparer))
                result.Add(pair.Id, new(pair.Id, codex, claude, row.GetString(0), row.GetString(3), row.GetString(4)));
        }
        return result;
    }
}
