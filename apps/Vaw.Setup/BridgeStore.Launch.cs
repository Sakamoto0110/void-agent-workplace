using Microsoft.Data.Sqlite;
using System.IO;

namespace Vaw.Bridge;

// The Bridge UUID is allocated before the first turn. Desktop and its CLI
// session can each assign a separate identity when opening an environment.
internal sealed record NativeClaudeSession(Guid DesktopId, Guid CliId, string EnvironmentId);

internal sealed record PairedChatResult(string PairId, Guid CodexThread, Guid ClaudeSession,
    string Title, string CodexRoot, string ClaudeRoot)
{
    // CodexRoot and ClaudeRoot are always Git checkouts used by bridge_connect.
    // A workspace start changes the client's cwd, never the authorized routes.
    internal string? WorkspaceRoot { get; init; }
    internal NativeClaudeSession? NativeClaude { get; init; }
    internal string CodexDirectory => WorkspaceRoot ?? CodexRoot;
    internal string ClaudeDirectory => WorkspaceRoot ?? ClaudeRoot;
}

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

    // Polling only observes the second join. ConfirmLaunch reauthorizes the
    // complete scope and both exact memberships before enabling traffic.
    internal bool HasClaudeJoin(string pair, Guid chat, string checkout)
    {
        if (chat == Guid.Empty || !File.Exists(Database)) return false;
        using var db = Open();
        if (!HasTable(db, null, "pending_launch")) return false;
        using var query = Sql(db, null, """
            SELECT m.checkout FROM pairing p JOIN pending_launch l ON l.pair=p.id
            JOIN member m ON m.pair=p.id AND m.role='claude' AND m.chat=$chat
            WHERE p.id=$pair AND p.enabled=1 AND p.invite_until>$now
            """, ("$pair",pair), ("$chat",chat.ToString()), ("$now",Now()));
        return query.ExecuteScalar() is string joined && PathComparer.Equals(joined, checkout);
    }

    private PairTarget LaunchTarget(SqliteConnection db, SqliteTransaction? tx, string scope, string root,
        PairedChatResult launch, bool starting)
    {
        // Check the saved session IDs and both MCP checkouts again on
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
        if (launch.WorkspaceRoot != null && (!PathComparer.Equals(launch.WorkspaceRoot, root) ||
            projects.Contains(root, PathComparer)))
            throw new InvalidOperationException("The selected workspace has changed.");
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
        if (launch.WorkspaceRoot != null)
        {
            // Keep older paired_launch records and their original repository starts intact.
            using var mark = Sql(db, tx, """
                CREATE TABLE IF NOT EXISTS workspace_launch(
                    pair TEXT PRIMARY KEY REFERENCES paired_launch(pair) ON DELETE CASCADE);
                INSERT INTO workspace_launch(pair) VALUES($pair);
                """, ("$pair",launch.PairId));
            mark.ExecuteNonQuery();
        }
        if (launch.NativeClaude is { } native)
        {
            // Also check for an existing binding in this write transaction.
            // Another window may have linked the same session during startup.
            if (!ValidNativeSession(native) || DesktopBindings(db, tx,
                    $"https://claude.ai/epitaxy/local_{native.DesktopId:D}", native.DesktopId, native.CliId)
                .Any(id => id != launch.PairId))
                throw new InvalidOperationException("The Claude Desktop session is invalid or already paired.");
            using var record = Sql(db, tx, """
                CREATE TABLE IF NOT EXISTS native_claude_launch(
                    pair TEXT PRIMARY KEY REFERENCES paired_launch(pair) ON DELETE CASCADE,
                    desktop_id TEXT NOT NULL, cli_id TEXT NOT NULL, environment_id TEXT NOT NULL);
                INSERT INTO native_claude_launch(pair,desktop_id,cli_id,environment_id)
                    VALUES($pair,$desktop,$cli,$environment);
                """, ("$pair",launch.PairId), ("$desktop",native.DesktopId.ToString()),
                ("$cli",native.CliId.ToString()), ("$environment",native.EnvironmentId));
            record.ExecuteNonQuery();
        }
        token.ThrowIfCancellationRequested();
        tx.Commit();
    }

    internal string[] CheckReopen(string scope, string root, PairedChatResult launch, CancellationToken token)
    {
        using var db = Open();
        using var tx = BeginAuthorized(db, t => LaunchTarget(db, t, scope, root, launch, starting: false), out var target, token);
        using var query = SavedLaunchQuery(db, tx);
        query.Parameters["$pair"].Value = launch.PairId;
        using (var row = query.ExecuteReader())
        {
            if (!row.Read() || !PathComparer.Equals(launch.WorkspaceRoot, GetText(row, 5)))
                throw new InvalidOperationException("The saved starting folder changed. Refresh Bridge.");
            if (!TryReadNativeSession(row, out var native) || native != launch.NativeClaude)
                throw new InvalidOperationException("The saved Claude session or environment changed. Refresh Bridge.");
        }
        var allowed = Routes(db, tx, target).Select(route => route.Project).ToHashSet(PathComparer);
        if (!allowed.Contains(launch.CodexRoot) || !allowed.Contains(launch.ClaudeRoot))
            throw new InvalidOperationException("The saved repositories no longer belong to this pairing.");
        return allowed.ToArray();
    }

    // Databases from earlier versions can lack either optional table.
    private static SqliteCommand SavedLaunchQuery(SqliteConnection db, SqliteTransaction tx)
    {
        bool workspace = HasTable(db, tx, "workspace_launch");
        bool native = HasTable(db, tx, "native_claude_launch");
        var query = Sql(db, tx, $"""
            SELECT l.title,l.codex,l.claude,l.codex_root,l.claude_root,
                {(workspace ? "(SELECT p.scope_root FROM pairing p JOIN workspace_launch w ON w.pair=p.id WHERE p.id=l.pair)" : "NULL")},
                {(native ? "n.desktop_id,n.cli_id,n.environment_id" : "NULL,NULL,NULL")}
            FROM paired_launch l
            {(native ? "LEFT JOIN native_claude_launch n ON n.pair=l.pair" : "")}
            WHERE l.pair=$pair
            """);
        query.Parameters.Add("$pair", SqliteType.Text);
        return query;
    }

    private static bool ValidNativeSession(NativeClaudeSession session) =>
        session.DesktopId != Guid.Empty && session.CliId != Guid.Empty &&
        !string.IsNullOrWhiteSpace(session.EnvironmentId) && !session.EnvironmentId.Any(char.IsControl);

    private static bool TryReadNativeSession(SqliteDataReader row, out NativeClaudeSession? session)
    {
        session = null;
        if (row.IsDBNull(6) && row.IsDBNull(7) && row.IsDBNull(8)) return true;
        if (!Guid.TryParseExact(GetText(row, 6), "D", out var desktop) ||
            !Guid.TryParseExact(GetText(row, 7), "D", out var cli) || GetText(row, 8) is not { } environment)
            return false;
        session = new(desktop, cli, environment);
        return ValidNativeSession(session);
    }

    internal Dictionary<string, PairedChatResult> LaunchedChats(IReadOnlyList<Pairing> pairs)
    {
        var result = new Dictionary<string, PairedChatResult>();
        if (pairs.Count == 0) return result;
        using var db = Open();
        using var tx = db.BeginTransaction(deferred: true);
        if (!HasTable(db, tx, "paired_launch")) return result;
        using var query = SavedLaunchQuery(db, tx);
        var id = query.Parameters["$pair"];
        foreach (var pair in pairs.Where(p => p.Enabled && p.Codex != null && p.Claude != null))
        {
            id.Value = pair.Id;
            using var row = query.ExecuteReader();
            if (row.Read() && row.GetString(1) == pair.Codex && row.GetString(2) == pair.Claude &&
                Guid.TryParse(pair.Codex, out var codex) && Guid.TryParse(pair.Claude, out var claude) &&
                PathComparer.Equals(pair.CodexCheckout, row.GetString(3)) && PathComparer.Equals(pair.ClaudeCheckout, row.GetString(4)) &&
                pair.Projects.Contains(row.GetString(3), PathComparer) && pair.Projects.Contains(row.GetString(4), PathComparer) &&
                TryReadNativeSession(row, out var native))
                result.Add(pair.Id, new(pair.Id, codex, claude, row.GetString(0), row.GetString(3), row.GetString(4))
                {
                    WorkspaceRoot = GetText(row, 5),
                    NativeClaude = native
                });
        }
        return result;
    }
}
