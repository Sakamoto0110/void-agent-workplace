using System.IO;
using Microsoft.Data.Sqlite;
using Vaw.Setup;

namespace Vaw.Bridge;

internal sealed record RemovedPairing(string PairId, string? Title, string Reason, string RemovedAt, string? DeletedAt);

internal sealed partial class BridgeStore
{
    private sealed record SessionTarget(string Pair, string Scope, string Root, string? Codex, string? Claude,
        string? CodexSeen, string? ClaudeSeen, Guid? Thread, Guid? Desktop, bool Closed);
    private readonly record struct Missing(bool Codex, DateTimeOffset? DeletedAt)
    {
        internal bool Claude => DeletedAt.HasValue;
    }

    // Manual MCP chat IDs are opaque. Only Setup launch receipts and verified
    // Desktop URLs establish a relationship with a client's native chat ID.
    private static Dictionary<string, SessionTarget> SessionTargets(SqliteConnection db, SqliteTransaction tx,
        string? selected = null)
    {
        bool launches = HasTable(db, tx, "paired_launch");
        bool native = launches && HasTable(db, tx, "native_claude_launch");
        bool links = HasDesktopTables(db, tx);
        using var select = Sql(db, tx, $"""
            SELECT p.id,p.scope,p.scope_root,c.chat,a.chat,c.seen,a.seen,p.enabled,
                {(launches ? "l.codex,l.claude" : "NULL,NULL")},
                {(native ? "n.desktop_id" : "NULL")},{(links ? "d.conversation" : "NULL")}
            FROM pairing p
            LEFT JOIN member c ON p.id=c.pair AND c.role='codex'
            LEFT JOIN member a ON p.id=a.pair AND a.role='claude'
            {(launches ? "LEFT JOIN paired_launch l ON p.id=l.pair AND c.chat=l.codex AND a.chat=l.claude AND c.checkout=l.codex_root COLLATE NOCASE AND a.checkout=l.claude_root COLLATE NOCASE" : "")}
            {(native ? "LEFT JOIN native_claude_launch n ON n.pair=l.pair" : "")}
            {(links ? "LEFT JOIN desktop_link d ON p.id=d.pair AND d.chat=a.chat" : "")}
            WHERE ($pair IS NULL AND p.enabled=1) OR p.id=$pair
            """, ("$pair", (object?)selected ?? DBNull.Value));
        using var rows = select.ExecuteReader();
        var result = new Dictionary<string, SessionTarget>();
        while (rows.Read())
        {
            const string prefix = "https://claude.ai/epitaxy/local_";
            string? desktop = GetText(rows, 10) ?? GetText(rows, 9);
            if (desktop == null && GetText(rows, 11) is { } url && url.StartsWith(prefix, StringComparison.Ordinal))
                desktop = url[prefix.Length..];
            string pair = rows.GetString(0);
            result.Add(pair, new(pair, rows.GetString(1), rows.GetString(2), GetText(rows, 3), GetText(rows, 4),
                GetText(rows, 5), GetText(rows, 6),
                Guid.TryParseExact(GetText(rows, 8), "D", out var thread) ? thread : null,
                Guid.TryParseExact(desktop, "D", out var id) ? id : null, !rows.GetBoolean(7)));
        }
        return result;
    }

    private Dictionary<string, SessionTarget> ReadTargets(string? selected = null)
    {
        if (!File.Exists(Database)) return [];
        using var db = Open();
        using var tx = db.BeginTransaction(deferred: true);
        return SessionTargets(db, tx, selected);
    }

    // This cache only reduces read-only metadata checks during timer ticks.
    // Never use cached results for removal, reopening or sending a ping.
    private readonly System.Collections.Concurrent.ConcurrentDictionary<string, (SessionTarget Target, Missing Result, long Until)>
        sessionChecks = new();

    private Missing InspectSessions(SessionTarget target, bool refresh)
    {
        if (target.Closed || (target.Thread == null && target.Desktop == null)) return default;
        long now = Environment.TickCount64;
        if (!refresh && sessionChecks.TryGetValue(target.Pair, out var hit) && hit.Target == target && hit.Until > now)
            return hit.Result;
        DateTimeOffset? deletion = target.Desktop is { } desktop ? ClaudeSessionFolders.DeletedAt(desktop) : null;
        if (!DateTimeOffset.TryParse(target.ClaudeSeen, out var seen) ||
            deletion?.ToUnixTimeMilliseconds() < seen.ToUnixTimeMilliseconds()) deletion = null;
        bool codex = target.Thread is { } thread && CodexSessionPresence.Present(thread) == false;
        var missing = new Missing(codex, deletion);
        sessionChecks[target.Pair] = (target, missing, now + 8000);
        return missing;
    }

    internal IReadOnlyList<Pairing> DisplaySessions(IReadOnlyList<Pairing> pairs, bool refresh)
    {
        if (!pairs.Any(pair => pair.Enabled)) return pairs;
        var targets = ReadTargets();
        return pairs.Select(pair =>
        {
            if (!pair.Enabled || !targets.TryGetValue(pair.Id, out var target) ||
                pair.Codex != target.Codex || pair.Claude != target.Claude) return pair;
            var missing = InspectSessions(target, refresh);
            bool codex = missing.Codex && !pair.CodexListening;
            bool claude = missing.Claude && !pair.ClaudeListening;
            return codex || claude ? pair with
            {
                Enabled = false, CodexUnavailable = codex, ClaudeUnavailable = claude
            } : pair;
        }).ToArray();
    }

    internal IReadOnlyList<BridgeLink> DisplayLinks() => VisibleLinks(null);

    internal IReadOnlyList<BridgeLink> VisibleLinks(IReadOnlyList<Installation>? installations)
    {
        var links = LinkedPairings();
        if (links.Count == 0) return links;
        var targets = ReadTargets();
        return links.Where(link =>
        {
            if (!targets.TryGetValue(link.PairId, out var target)) return false;
            var missing = InspectSessions(target, installations == null);
            if (missing.Claude && installations != null && !link.CodexListening && !link.ClaudeListening &&
                installations.Any(row => !row.IsMember && row.State == "resolved" && !row.Paused && row.SkillsEnabled &&
                    row.Id == target.Scope && PathComparer.Equals(row.Root, target.Root)))
                RecheckDeletion(target, CancellationToken.None);
            return (!missing.Codex || link.CodexListening) && (!missing.Claude || link.ClaudeListening);
        }).ToArray();
    }

    internal void RequireAvailable(string scope, string root, string pair)
    {
        if (!ReadTargets(pair).TryGetValue(pair, out var target) || target.Closed ||
            target.Scope != scope || !PathComparer.Equals(target.Root, root) || InspectSessions(target, true) != default)
            throw new InvalidOperationException("This pairing is unavailable. Refresh to check both chats.");
    }

    // A missing index entry is never sufficient for automatic removal. Use
    // Claude Desktop's exact deletion marker, after its last known contact.
    internal void ReconcileDeleted(string scope, string root, CancellationToken token)
    {
        foreach (var target in ReadTargets().Values)
        {
            token.ThrowIfCancellationRequested();
            if (target.Scope != scope || !PathComparer.Equals(target.Root, root) || target.Desktop == null ||
                !InspectSessions(target, false).Claude) continue;
            RecheckDeletion(target, token);
        }
    }

    private void RecheckDeletion(SessionTarget target, CancellationToken token)
    {
        if (InspectSessions(target, true).DeletedAt is { } deletion)
            RemoveSession(target, deletion, token);
    }

    // Manual removal always rechecks the selected row and the live evidence.
    internal void RemovePairing(string scope, string root, Pairing expected) =>
        RemovePairingCore(scope, root, expected, null, CancellationToken.None);

    private void RemovePairingCore(string scope, string root, Pairing expected,
        Action<SqliteConnection, SqliteTransaction>? revalidate, CancellationToken token)
    {
        static InvalidOperationException Changed() => new("The pairing changed. Refresh and review it again.");
        if ((!expected.Unavailable && !expected.Closed) || expected.Starting || expected.Scope != scope ||
            !ReadTargets(expected.Id).TryGetValue(expected.Id, out var target) || target.Scope != scope ||
            !PathComparer.Equals(root, target.Root) || target.Closed != expected.Closed ||
            target.Codex != expected.Codex || target.Claude != expected.Claude ||
            target.CodexSeen != expected.CodexSeen || target.ClaudeSeen != expected.ClaudeSeen)
            throw Changed();
        var missing = InspectSessions(target, true);
        if (!target.Closed && (missing.Codex != expected.CodexUnavailable || missing.Claude != expected.ClaudeUnavailable))
            throw Changed();
        if (!RemoveSession(target, null, token, revalidate)) throw Changed();
    }

    private bool RemoveSession(SessionTarget target, DateTimeOffset? deletion, CancellationToken token,
        Action<SqliteConnection, SqliteTransaction>? revalidate = null)
    {
        token.ThrowIfCancellationRequested();
        string pair = target.Pair;
        using var db = Open();
        using var tx = db.BeginTransaction();
        if (SessionTargets(db, tx, pair).GetValueOrDefault(pair) != target || Starting(db, tx, pair) ||
            Listening(db, tx, pair, "codex") || Listening(db, tx, pair, "claude")) return false;
        revalidate?.Invoke(db, tx);

        // The disabled parent preserves retention for existing history. Drop all
        // routable identities and launch receipts in the same transaction.
        bool titles = HasTable(db, tx, "paired_launch");
        using var archive = Sql(db, tx, $"""
            CREATE TABLE IF NOT EXISTS pairing_removal(
                pair TEXT PRIMARY KEY, title TEXT, reason TEXT NOT NULL, removed_at TEXT NOT NULL, deleted_at TEXT);
            INSERT INTO pairing_removal(pair,title,reason,removed_at,deleted_at)
                VALUES($id,{(titles ? "(SELECT title FROM paired_launch WHERE pair=$id)" : "NULL")},$reason,$now,$deleted);
            """, ("$id",pair), ("$reason",deletion.HasValue ? "claude-deleted" : "manual"), ("$now",Now()),
            ("$deleted",deletion.HasValue ? When(deletion.Value) : (object)DBNull.Value));
        archive.ExecuteNonQuery();
        ClosePair(db, tx, target.Scope, pair);
        foreach (var table in new[] { "native_claude_launch", "workspace_launch", "paired_launch", "member" })
        {
            if (!HasTable(db, tx, table)) continue;
            using var clear = Sql(db, tx, $"DELETE FROM {table} WHERE pair=$pair", ("$pair", pair));
            clear.ExecuteNonQuery();
        }
        token.ThrowIfCancellationRequested();
        tx.Commit();
        sessionChecks.TryRemove(pair, out _);
        return true;
    }

    internal IReadOnlyList<RemovedPairing> RemovalHistory(string scope, string root)
    {
        if (!File.Exists(Database)) return [];
        using var db = Open();
        if (!HasTable(db, null, "pairing_removal")) return [];
        using var query = Sql(db, null, """
            SELECT r.pair,r.title,r.reason,r.removed_at,r.deleted_at
            FROM pairing_removal r JOIN pairing p ON p.id=r.pair
            WHERE p.scope=$scope AND p.scope_root=$root COLLATE NOCASE ORDER BY r.rowid DESC
            """, ("$scope",scope), ("$root",root));
        using var rows = query.ExecuteReader();
        var events = new List<RemovedPairing>();
        while (rows.Read())
            events.Add(new(rows.GetString(0),GetText(rows,1),rows.GetString(2),rows.GetString(3),GetText(rows,4)));
        return events;
    }
}
