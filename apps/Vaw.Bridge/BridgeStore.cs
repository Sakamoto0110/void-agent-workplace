using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

// The packaged executable inherits the platform file version. Both the
// MCP handshake and the optional Desktop bundle identify this server release.
internal static class BridgeRelease
{
    internal const string Version = "1.3.0";
}

internal sealed record Pairing(string Id, string Scope, string Project, string Repository, string? Codex, string? Claude,
    string? CodexSeen, string? ClaudeSeen, string InviteUntil, bool Enabled, bool KeepText, int Days)
{
    public IReadOnlyList<string> Projects { get; init; } = [Project];
    public string? CodexCheckout { get; init; }
    public string? ClaudeCheckout { get; init; }
    public bool Closed { get; init; }
    public bool Expired { get; init; }
    public bool Starting { get; init; }
    public bool CodexListening { get; init; }
    public bool ClaudeListening { get; init; }
    public string? SavedTitle { get; init; }
    // Desktop display hints only. Never use them to change Bridge authority.
    internal bool CodexUnavailable { get; init; }
    internal bool ClaudeUnavailable { get; init; }
    internal bool Unavailable => CodexUnavailable || ClaudeUnavailable;
}
internal sealed record Exchange(string Id, string Pair, string Sender, string Queued, string? Read, string? Replied,
    string? Collected, string? Question, string? Answer, bool SetupProbe = false, string? ProbeResult = null);
internal sealed record BridgeFailure(string Time, string Role, string Operation, string Detail);
internal sealed record Invitation(string Id, string Code);
internal sealed record BridgeRepository(string Name, string Root);
internal sealed record BridgeScope(string Kind, string Id, string Root, BridgeRepository[] Repositories);
internal sealed record BridgeLink(string Scope, string Root, string[] Projects,
    bool CodexJoined, bool ClaudeJoined, bool CodexListening, bool ClaudeListening)
{
    internal string PairId { get; init; } = "";
}
internal sealed record BridgeResponse(string State, string? RequestId = null, string? Message = null, string? Project = null)
{
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    public string? Checkout { get; init; }
    [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    public BridgeScope? Scope { get; init; }
}

internal sealed partial class BridgeStore(string vawRoot)
{
    private static readonly StringComparison PathComparison = OperatingSystem.IsWindows()
        ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
    public string Runtime { get; } = Path.GetFullPath(vawRoot);
    public bool IsEnabled(string scope, string root, string? project = null)
    {
        CheckSelection(scope, root, project == null ? [] : [project]);
        if (!File.Exists(Database)) return false;
        using var db = Open();
        return BridgeEnabled(db, null, scope, root, project);
    }

    public void SetEnabled(string scope, string root, bool enabled, string? project = null)
    {
        CheckSelection(scope, root, project == null ? [] : [project]);
        if (enabled && project is not null) EnsureAllowed(scope, root, project);
        using var db = Open(create: true);
        using var tx = db.BeginTransaction();
        // The original primary key is case-sensitive. Match the authorization
        // reader and update any older aliases together, including a denial.
        using var command = project is null
            ? Sql(db, tx, """
                UPDATE bridge_scope SET enabled=$enabled WHERE scope=$scope AND root=$root COLLATE NOCASE;
                INSERT INTO bridge_scope(scope,root,enabled) SELECT $scope,$root,$enabled WHERE changes()=0;
                """, ("$scope",scope), ("$root",root), ("$enabled",enabled))
            : Sql(db, tx, """
                UPDATE bridge_member SET enabled=$enabled
                    WHERE scope=$scope AND root=$root COLLATE NOCASE AND project=$project COLLATE NOCASE;
                INSERT INTO bridge_member(scope,root,project,enabled)
                    SELECT $scope,$root,$project,$enabled WHERE changes()=0;
                """, ("$scope",scope), ("$root",root), ("$enabled",enabled), ("$project",project));
        command.ExecuteNonQuery();
        tx.Commit();
    }

    public Task<Invitation> CreatePairAsync(string scope, string scopeRoot, string projectRoot, bool keepText, int days) =>
        CreateInvitationAsync(scope, scopeRoot, [projectRoot], keepText, days);

    public async Task<(string Pair, BridgeResponse Connection)> JoinAsync(
        string role, Guid chat, string code, string checkout, CancellationToken token)
    {
        if (role is not ("codex" or "claude") || chat == Guid.Empty || !Path.IsPathFullyQualified(checkout))
            throw new InvalidOperationException("Supply a chat UUID and the absolute path to its Git checkout.");
        string project = await ReadGitAsync(checkout, "--show-toplevel", token);
        string common = await ReadGitAsync(checkout, "--git-common-dir", token);
        using var db = OpenTraffic();
        PairTarget InvitationTarget(SqliteTransaction? tx)
        {
            bool reconnect = string.IsNullOrWhiteSpace(code);
            var candidates = new List<PairTarget>();
            using (var query = Sql(db, tx, """
                SELECT p.id,p.scope,p.scope_root,p.project,p.repository,p.invite_until,m.chat,peer.chat
                FROM pairing p
                LEFT JOIN member m ON m.pair=p.id AND m.role=$role
                LEFT JOIN member peer ON peer.pair=p.id AND peer.role<>$role
                WHERE p.enabled=1 AND (($empty=0 AND p.invite_hash=$hash) OR ($empty=1 AND m.chat=$chat))
                ORDER BY p.rowid DESC
                """, ("$role",role), ("$hash",Hash(code.Trim().ToUpperInvariant())),
                ("$empty",reconnect), ("$chat",chat.ToString())))
            using (var record = query.ExecuteReader())
            {
                while (record.Read())
                {
                    bool returning = GetText(record, 6) == chat.ToString();
                    if (!returning && (GetText(record, 6) is not null || GetText(record, 7) == chat.ToString()))
                        throw new InvalidOperationException("This invitation already has a participant for this role.");
                    if (!returning && string.CompareOrdinal(record.GetString(5), Now()) < 0)
                        throw new InvalidOperationException("The invitation expired. Create a new one in VAW Setup.");
                    candidates.Add(new(record.GetString(0), record.GetString(1), record.GetString(2),
                        record.GetString(3), record.GetString(4)));
                }
            }

            if (!reconnect && candidates.Count == 1) return candidates[0];
            var matches = candidates.Where(candidate =>
            {
                if (InvitationExpired(db, tx, candidate.Pair) || Starting(db, tx, candidate.Pair)) return false;
                try { return Routes(db, tx, candidate).Any(r => r.Repository.Equals(common, PathComparison)); }
                catch (InvalidOperationException) { return false; }
            }).Take(2).ToArray();
            return matches.Length switch
            {
                1 => matches[0],
                0 => throw new InvalidOperationException("The invitation or Git repository does not match."),
                _ => throw new InvalidOperationException("Multiple pairings match this chat and checkout. Supply the intended invitation code.")
            };
        }
        using var tx = BeginAuthorized(db, InvitationTarget, out var target, token);
        string pair = target.Pair;
        CheckLifecycle(db, tx, pair, joining: true);
        if (role == "claude" && ReadDesktopLink(db, tx, pair) is { } desktop && desktop.Chat != chat)
            throw new InvalidOperationException("Use the Claude chat identity supplied by VAW Setup.");
        // Give a valid invite holder the repository names without joining or
        // exposing a checkout path. Unknown codes never reach this point.
        var routes = Routes(db, tx, target);
        var member = routes.SingleOrDefault(r => r.Repository.Equals(common, PathComparison));
        if (member == null)
            throw new InvalidOperationException("The Git repository does not match this invitation. Use your checkout of " +
                string.Join(" or ", routes.Select(r => Path.GetFileName(r.Project))) + ".");
        // A workspace can authorize only one member. Preserve the distinction
        // between its registered root, the selected member and a linked checkout.
        var kind = routes.Length == 1 && target.Root.Equals(member.Project, PathComparison) ? "project" : "workspace";
        var response = new BridgeResponse("connected", Project: member.Project)
        {
            Checkout = project,
            Scope = new(kind, target.Scope, target.Root, routes.Select(route =>
                new BridgeRepository(Path.GetFileName(route.Project), route.Project)).ToArray())
        };
        using var update = Sql(db, tx, """
            INSERT INTO member(pair,role,chat,checkout,seen) VALUES($pair,$role,$chat,$checkout,$seen)
            ON CONFLICT(pair,role) DO UPDATE SET checkout=excluded.checkout, seen=excluded.seen
            """, ("$pair",pair), ("$role",role), ("$chat",chat.ToString()), ("$checkout",project), ("$seen",Now()));
        update.ExecuteNonQuery();
        token.ThrowIfCancellationRequested();
        tx.Commit();
        return (pair, response);
    }

    public void Send(string pair, string role, Guid chat, Guid request, string text, CancellationToken cancellationToken = default)
    {
        CheckText(request, text);
        using var db = OpenTraffic();
        using var tx = BeginMember(db, pair, role, chat, cancellationToken);
        Enqueue(db, tx, pair, role, request, text);
        cancellationToken.ThrowIfCancellationRequested();
        tx.Commit();
    }

    private static void Enqueue(SqliteConnection db, SqliteTransaction tx, string pair, string role, Guid request, string text)
    {
        using var hasPeer = Sql(db, tx, "SELECT 1 FROM member WHERE pair=$pair AND role<>$role", ("$pair",pair), ("$role",role));
        if (hasPeer.ExecuteScalar() is null)
            throw new InvalidOperationException("The other chat has not joined this pairing.");
        string digest = Hash(text);
        using var existing = Sql(db, tx, "SELECT 1 FROM message WHERE id=$id AND (pair<>$pair OR sender<>$role OR question_hash<>$digest)",
            ("$id",request.ToString()), ("$pair",pair), ("$role",role), ("$digest",digest));
        if (existing.ExecuteScalar() is not null)
            throw new InvalidOperationException("The request UUID already belongs to another message.");
        using var insert = Sql(db, tx, """
            INSERT OR IGNORE INTO message(id,pair,sender,queued,question,question_hash) VALUES($id,$pair,$role,$now,$text,$digest)
            """, ("$id",request.ToString()), ("$pair",pair), ("$role",role), ("$now",Now()), ("$text",text), ("$digest",digest));
        insert.ExecuteNonQuery();
    }

    public BridgeResponse Poll(string pair, string role, Guid chat, Guid? request, CancellationToken cancellationToken = default) =>
        PollCore(pair, role, chat, request, null, cancellationToken);

    private BridgeResponse PollCore(string pair, string role, Guid chat, Guid? request, string? outgoing,
        CancellationToken cancellationToken)
    {
        using var db = OpenTraffic();
        using var tx = BeginMember(db, pair, role, chat, cancellationToken);
        if (outgoing != null) Enqueue(db, tx, pair, role, request!.Value, outgoing);
        if (request is Guid id)
        {
            string? answer;
            bool answered;
            using (var query = Sql(db, tx, """
                SELECT replied,answer FROM message WHERE pair=$pair AND sender=$role AND id=$id
                """, ("$pair",pair), ("$role",role), ("$id",id.ToString())))
            using (var record = query.ExecuteReader())
            {
                if (!record.Read())
                    throw new InvalidOperationException("The outgoing request is unknown in this pairing.");
                answered = !record.IsDBNull(0);
                answer = GetText(record, 1);
            }
            if (answered)
            {
                if (answer is null)
                    throw new InvalidOperationException("The collected answer has expired. Use a new request UUID.");
                using var acknowledge = Sql(db, tx, """
                    UPDATE message SET collected=COALESCE(collected,$now) WHERE id=$id
                    """, ("$now",Now()), ("$id",id.ToString()));
                acknowledge.ExecuteNonQuery();
                cancellationToken.ThrowIfCancellationRequested();
                tx.Commit();
                return new("answered", id.ToString(), answer);
            }
        }
        string? incomingId;
        string? question;
        using (var query = Sql(db, tx, """
            SELECT id,question FROM message WHERE pair=$pair AND sender<>$role AND replied IS NULL ORDER BY rowid LIMIT 1
            """, ("$pair",pair), ("$role",role)))
        using (var record = query.ExecuteReader())
        {
            incomingId = record.Read() ? record.GetString(0) : null;
            question = incomingId is null ? null : GetText(record, 1);
        }
        if (incomingId is not null)
        {
            using var read = Sql(db, tx, "UPDATE message SET read_at=COALESCE(read_at,$now) WHERE id=$id",
                ("$now",Now()), ("$id",incomingId));
            read.ExecuteNonQuery();
        }
        cancellationToken.ThrowIfCancellationRequested();
        tx.Commit();
        return incomingId is not null ? new("incoming", incomingId, question) : new(request.HasValue ? "pending" : "idle", request?.ToString());
    }

    public void Reply(string pair, string role, Guid chat, Guid request, string text, CancellationToken cancellationToken = default)
    {
        CheckText(request, text);
        using var db = OpenTraffic();
        using var tx = BeginMember(db, pair, role, chat, cancellationToken);
        using var update = Sql(db, tx, """
            UPDATE message SET replied=COALESCE(replied,$now), answer=CASE WHEN replied IS NULL THEN $text ELSE answer END,
            answer_hash=$digest, question=CASE WHEN (SELECT keep_text FROM pairing WHERE id=$pair)=1 THEN question ELSE NULL END
            WHERE pair=$pair AND id=$id AND sender<>$role AND (answer_hash IS NULL OR answer_hash=$digest)
            """, ("$now",Now()), ("$text",text), ("$digest",Hash(text)), ("$pair",pair), ("$id",request.ToString()), ("$role",role));
        if (update.ExecuteNonQuery() != 1)
            throw new InvalidOperationException("The request is unknown or already has a different reply.");
        cancellationToken.ThrowIfCancellationRequested();
        tx.Commit();
    }

    public void Revoke(string scope, string id)
    {
        using var db = Open();
        using var tx = db.BeginTransaction();
        ClosePair(db, tx, scope, id);
        tx.Commit();
    }

    private static void ClosePair(SqliteConnection db, SqliteTransaction tx, string scope, string id)
    {
        using var command = Sql(db, tx, """
            UPDATE pairing SET enabled=0,invite_hash=NULL WHERE scope=$scope AND id=$id;
            UPDATE message SET
                question=CASE WHEN (SELECT keep_text FROM pairing WHERE id=$id)=1 THEN question ELSE NULL END,
                answer=CASE WHEN (SELECT keep_text FROM pairing WHERE id=$id)=1 THEN answer ELSE NULL END
            WHERE pair IN(SELECT id FROM pairing WHERE id=$id AND scope=$scope);
            """, ("$scope",scope), ("$id",id));
        command.ExecuteNonQuery();
        ClearActivity(db, tx, id, scope);
    }

    public void Leave(string pair, string role, Guid chat, CancellationToken cancellationToken = default)
    {
        using var db = Open();
        using var tx = BeginMember(db, pair, role, chat, cancellationToken);
        using var command = Sql(db, tx, """
            UPDATE pairing SET enabled=0,invite_hash=NULL WHERE id=$pair;
            UPDATE message SET
                question=CASE WHEN (SELECT keep_text FROM pairing WHERE id=$pair)=1 THEN question ELSE NULL END,
                answer=CASE WHEN (SELECT keep_text FROM pairing WHERE id=$pair)=1 THEN answer ELSE NULL END
            WHERE pair=$pair;
            """, ("$pair",pair));
        command.ExecuteNonQuery();
        ClearActivity(db, tx, pair);
        cancellationToken.ThrowIfCancellationRequested();
        tx.Commit();
    }

    // Read-only navigation hints. A saved participant outlives its MCP process.
    // Do not prune history, fetch chat identities or run the access guard here.
    // Opening a pairing and operating on it still require the usual checks.
    internal IReadOnlyList<(string Scope, string Root, string Project)> LinkedProjects() =>
        LinkedPairings().SelectMany(link => link.Projects.Select(project => (link.Scope, link.Root, project))).Distinct().ToArray();

    internal IReadOnlyList<BridgeLink> LinkedPairings()
    {
        if (!File.Exists(Database)) return [];
        using var db = Open();
        using var tx = db.BeginTransaction(deferred: true);
        using var command = Sql(db, tx, """
            SELECT p.id, p.scope, p.scope_root, p.project, p.repository, c.pair IS NOT NULL, a.pair IS NOT NULL
            FROM pairing p LEFT JOIN member c ON c.pair=p.id AND c.role='codex'
            LEFT JOIN member a ON a.pair=p.id AND a.role='claude'
            WHERE p.enabled=1 AND (c.pair IS NOT NULL OR a.pair IS NOT NULL)
            """);
        var pairs = new List<(PairTarget Target, bool Codex, bool Claude)>();
        using (var rows = command.ExecuteReader())
            while (rows.Read()) pairs.Add((new(rows.GetString(0), rows.GetString(1), rows.GetString(2),
                rows.GetString(3), rows.GetString(4)), rows.GetBoolean(5), rows.GetBoolean(6)));
        var links = new List<BridgeLink>();
        foreach (var (pair, codex, claude) in pairs)
        {
            if (InvitationExpired(db, tx, pair.Pair) || Starting(db, tx, pair.Pair)) continue;
            Route[] routes;
            try { routes = Routes(db, tx, pair); }
            catch (InvalidOperationException) { continue; }
            if (!routes.All(route => BridgeEnabled(db, tx, pair.Scope, pair.Root, route.Project))) continue;
            links.Add(new(pair.Scope, pair.Root, routes.Select(route => route.Project).ToArray(), codex, claude,
                codex && Listening(db, tx, pair.Pair, "codex"), claude && Listening(db, tx, pair.Pair, "claude"))
                { PairId = pair.Pair });
        }
        tx.Commit();
        return links.ToArray();
    }

    // UI hints only, never read by an authorization or navigation decision.
    // A manual refresh discards hints. SQLite suspension and lease state are live.
    private readonly System.Collections.Concurrent.ConcurrentDictionary<(string Scope, string Root, string Project), long>
        displayChecks = new();

    public IReadOnlyList<Pairing> List(string scope, string root) =>
        ReadPairings(scope, root, false, CancellationToken.None);

    internal IReadOnlyList<Pairing> ListForDisplay(string scope, string root, CancellationToken token) =>
        ReadPairings(scope, root, true, token);

    internal IReadOnlyList<Pairing> RefreshList(string scope, string root, CancellationToken token) =>
        ReadPairings(scope, root, false, token);

    private IReadOnlyList<Pairing> ReadPairings(string scope, string root, bool periodic, CancellationToken token)
    {
        CheckSelection(scope, root, []);
        token.ThrowIfCancellationRequested();
        if (!periodic) displayChecks.Clear();
        if (!File.Exists(Database)) return [];
        using var db = Open();
        if (!periodic) Prune(db);
        bool titles = HasTable(db, null, "paired_launch");
        bool removals = HasTable(db, null, "pairing_removal");
        using var command = Sql(db, null, $"""
            SELECT p.id,p.scope,p.project,p.repository,c.chat,a.chat,c.seen,a.seen,p.invite_until,p.enabled,p.keep_text,p.days,p.scope_root,
                c.checkout,a.checkout,{(titles ? "l.title" : "NULL")}
            FROM pairing p LEFT JOIN member c ON c.pair=p.id AND c.role='codex'
            LEFT JOIN member a ON a.pair=p.id AND a.role='claude'
            {(titles ? "LEFT JOIN paired_launch l ON l.pair=p.id AND l.codex=c.chat AND l.claude=a.chat" : "")}
            WHERE p.scope=$scope
                {(removals ? "AND NOT EXISTS(SELECT 1 FROM pairing_removal r WHERE r.pair=p.id)" : "")}
            ORDER BY p.rowid DESC
            """, ("$scope",scope));
        var pairs = new List<Pairing>();
        using (var records = command.ExecuteReader())
        {
            while (records.Read())
            {
                if (!records.GetString(12).Equals(root, PathComparison)) continue;
                pairs.Add(new(records.GetString(0), records.GetString(1), records.GetString(2), records.GetString(3),
                    GetText(records,4), GetText(records,5), GetText(records,6), GetText(records,7), records.GetString(8),
                    records.GetBoolean(9), records.GetBoolean(10), records.GetInt32(11))
                {
                    Closed = !records.GetBoolean(9),
                    CodexCheckout = GetText(records, 13), ClaudeCheckout = GetText(records, 14),
                    SavedTitle = GetText(records, 15)
                });
            }
        }

        // Status is a snapshot. Verify each project once per list, outside the reader.
        var allowed = new HashSet<string>(PathComparer);
        var deniedSets = new HashSet<string>(PathComparer);
        for (int i = 0; i < pairs.Count; i++)
        {
            token.ThrowIfCancellationRequested();
            var pair = pairs[i];
            string[] projects;
            try
            {
                projects = Routes(db, null, new(pair.Id, scope, root, pair.Project, pair.Repository))
                    .Select(route => route.Project).ToArray();
            }
            catch (InvalidOperationException)
            {
                // Keep a damaged row closable without fabricating a scope or
                // preventing inspection of unrelated conversations.
                pairs[i] = pair with { Enabled = false, Projects = [] };
                continue;
            }
            bool expired = !pair.Closed && InvitationExpired(db, null, pair.Id);
            bool starting = !pair.Closed && Starting(db, null, pair.Id);
            if (starting && string.CompareOrdinal(pair.InviteUntil, Now()) <= 0)
            {
                starting = false;
                expired = true;
            }
            bool enabled = pair.Enabled && !expired && !starting;
            if (enabled)
            {
                enabled = projects.All(project => BridgeEnabled(db, null, scope, root, project));
                string[] unknown = projects.Where(project => !allowed.Contains(project) && (!periodic ||
                    !displayChecks.TryGetValue((scope,root,project), out long until) || Environment.TickCount64 >= until)).ToArray();
                string set = string.Join('\0', projects);
                if (deniedSets.Contains(set)) enabled = false;
                if (enabled && unknown.Length > 0)
                {
                    try
                    {
                        EnsureAllowedSet(scope, root, unknown, token);
                        foreach (var project in unknown)
                        {
                            allowed.Add(project);
                            displayChecks[(scope,root,project)] = Environment.TickCount64 + 30000;
                        }
                    }
                    catch (Exception error) when (error is InvalidOperationException or IOException or UnauthorizedAccessException)
                    {
                        enabled = false;
                        deniedSets.Add(set);
                    }
                }
            }
            pairs[i] = pair with
            {
                Projects = projects, Enabled = enabled, Expired = expired, Starting = starting,
                CodexListening = enabled && pair.Codex != null && Listening(db, null, pair.Id, "codex"),
                ClaudeListening = enabled && pair.Claude != null && Listening(db, null, pair.Id, "claude")
            };
        }
        return pairs;
    }

    public IReadOnlyList<Exchange> History(string scope, string pair)
    {
        if (!File.Exists(Database)) return [];
        using var db = Open();
        Prune(db);
        bool desktop = HasDesktopTables(db);
        using var command = Sql(db, null, $"""
            SELECT m.id,m.pair,sender,queued,read_at,replied,collected,
                CASE WHEN keep_text=1 THEN question END,CASE WHEN keep_text=1 THEN answer END,
                {(desktop ? "d.request IS NOT NULL,d.result" : "0,NULL")}
            FROM message m JOIN pairing p ON p.id=m.pair
            {(desktop ? "LEFT JOIN desktop_probe d ON d.request=m.id" : "")}
            WHERE p.scope=$scope AND m.pair=$pair ORDER BY m.rowid DESC LIMIT 500
            """, ("$scope",scope), ("$pair",pair));
        using var records = command.ExecuteReader();
        var history = new List<Exchange>();
        while (records.Read())
            history.Add(new(records.GetString(0),records.GetString(1),records.GetString(2),records.GetString(3),
                GetText(records,4),GetText(records,5),GetText(records,6),GetText(records,7),GetText(records,8),
                records.GetBoolean(9),GetText(records,10)));
        return history;
    }

    public void RecordFailure(string pair, string role, string operation, string detail)
    {
        using var db = Open();
        using var command = Sql(db, null, """
            INSERT INTO bridge_error(pair,time,role,operation,detail) VALUES($pair,$time,$role,$op,$detail)
            """, ("$pair",pair), ("$time",Now()), ("$role",role), ("$op",operation), ("$detail",detail));
        command.ExecuteNonQuery();
    }

    public IReadOnlyList<BridgeFailure> Failures(string scope, string pair)
    {
        using var db = Open();
        using var command = Sql(db, null, """
            SELECT time,role,operation,detail FROM bridge_error e JOIN pairing p ON p.id=e.pair
            WHERE p.scope=$scope AND p.id=$pair ORDER BY e.rowid DESC LIMIT 30
            """, ("$scope",scope), ("$pair",pair));
        using var records = command.ExecuteReader();
        var errors = new List<BridgeFailure>();
        while (records.Read())
            errors.Add(new(records.GetString(0), records.GetString(1), records.GetString(2), records.GetString(3)));
        return errors;
    }

    public string Snapshot()
    {
        if (!File.Exists(Database))
            throw new InvalidOperationException("Create a pairing before saving bridge history.");
        string directory = owner == null ? Path.Combine(Runtime, "mcp", "exports")
            : Path.Combine(owner.Root, ".governance", "mcp", "exports");
        CheckStoragePath(Path.Combine(directory, "history.sqlite"));
        Directory.CreateDirectory(directory);
        string path = Path.Combine(directory, "history.sqlite");
        string temporary = Path.Combine(directory, $".{Guid.NewGuid():N}.tmp");
        try
        {
            using (File.Open(temporary, FileMode.CreateNew)) { }
            using (var db = Open())
            {
                Prune(db);
                bool desktop = HasDesktopTables(db);
                using var groups = Sql(db, null, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='pairing_project'");
                bool hasGroups = groups.ExecuteScalar() != null;
                bool removals = HasTable(db, null, "pairing_removal");
                using var attach = Sql(db, null, "ATTACH DATABASE $file AS snapshot", ("$file",temporary));
                attach.ExecuteNonQuery();
                using var snapshot = Sql(db, null, $"""
                    BEGIN;
                    CREATE TABLE snapshot.pairing AS
                        SELECT id,scope,project,c.chat AS codex,a.chat AS claude,enabled,keep_text,days FROM pairing p
                        LEFT JOIN member c ON c.pair=p.id AND c.role='codex'
                        LEFT JOIN member a ON a.pair=p.id AND a.role='claude';
                    {(hasGroups ? "CREATE TABLE snapshot.pairing_project AS SELECT pair,project FROM pairing_project;" : "")}
                    {(removals ? "CREATE TABLE snapshot.pairing_removal AS SELECT pair,reason,removed_at,deleted_at FROM pairing_removal;" : "")}
                    CREATE TABLE snapshot.message AS SELECT m.id,m.pair,
                        {(desktop ? "CASE WHEN d.request IS NOT NULL THEN 'setup' ELSE sender END" : "sender")} AS sender,
                        queued,read_at,replied,collected,{(desktop ? "d.result" : "NULL")} AS probe_result,
                        CASE WHEN keep_text=1 THEN question END AS question,CASE WHEN keep_text=1 THEN answer END AS answer
                        FROM message m JOIN pairing p ON p.id=m.pair
                        {(desktop ? "LEFT JOIN desktop_probe d ON d.request=m.id" : "")};
                    CREATE TABLE snapshot.bridge_error AS SELECT pair,time,role,operation,detail FROM bridge_error;
                    COMMIT;
                    """);
                snapshot.ExecuteNonQuery();
            }
            File.Move(temporary, path, overwrite: true);
            return path;
        }
        finally
        {
            File.Delete(temporary);
        }
    }

    private SqliteConnection Open(bool create = false)
    {
        var lease = AcquireBridgeLease();
        try
        {
            var connection = OpenDatabase(create);
            // Share the maintenance barrier with Setup until the connection itself is disposed.
            string path = connection.DataSource;
            connection.Disposed += (_, _) =>
            {
                try { if (owner != null) FlushAfterClose(path, owner.InstallationId); }
                finally { lease.Dispose(); }
            };
            return connection;
        }
        catch
        {
            lease.Dispose();
            throw;
        }
    }

    private SqliteConnection OpenDatabase(bool create)
    {
        if (owner != null) create = false;
        if (create) Directory.CreateDirectory(Path.GetDirectoryName(Database)!);
        var db = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = Database, DefaultTimeout = 5, Pooling = false,
            Mode = create ? SqliteOpenMode.ReadWriteCreate : SqliteOpenMode.ReadWrite
        }.ToString());
        try
        {
            db.Open();
            if (owner != null)
            {
                VerifyLocalIdentity(db, null);
                PrepareLocalAudit(db, owner.InstallationId);
            }
            if (create)
            {
                using var schema = Sql(db, null, """
                    PRAGMA journal_mode=WAL;
                    CREATE TABLE IF NOT EXISTS bridge_scope(scope TEXT,root TEXT,enabled INTEGER NOT NULL,PRIMARY KEY(scope,root));
                    CREATE TABLE IF NOT EXISTS bridge_member(scope TEXT,root TEXT,project TEXT,enabled INTEGER NOT NULL,
                        PRIMARY KEY(scope,root,project));
                    CREATE TABLE IF NOT EXISTS pairing(id TEXT PRIMARY KEY,scope TEXT NOT NULL,scope_root TEXT NOT NULL,project TEXT NOT NULL,
                        repository TEXT NOT NULL,invite_hash TEXT UNIQUE,invite_until TEXT NOT NULL,keep_text INTEGER NOT NULL,
                        days INTEGER NOT NULL,enabled INTEGER NOT NULL DEFAULT 1);
                    CREATE TABLE IF NOT EXISTS member(pair TEXT NOT NULL,role TEXT NOT NULL,chat TEXT NOT NULL,checkout TEXT NOT NULL,
                        seen TEXT NOT NULL,PRIMARY KEY(pair,role));
                    CREATE TABLE IF NOT EXISTS message(id TEXT PRIMARY KEY,pair TEXT NOT NULL,sender TEXT NOT NULL,queued TEXT NOT NULL,
                        read_at TEXT,replied TEXT,collected TEXT,question TEXT,question_hash TEXT NOT NULL,answer TEXT,answer_hash TEXT);
                    CREATE TABLE IF NOT EXISTS bridge_error(pair TEXT NOT NULL,time TEXT NOT NULL,role TEXT NOT NULL,
                        operation TEXT NOT NULL,detail TEXT NOT NULL);
                    CREATE INDEX IF NOT EXISTS message_pair ON message(pair, sender, replied);
                    """);
                schema.ExecuteNonQuery();
            }
            return db;
        }
        catch
        {
            db.Dispose();
            throw;
        }
    }

    private readonly record struct PairTarget(string Pair, string Scope, string Root, string Project, string Repository);

    // No reader or SQLite transaction may survive across the external policy check.
    // Repeat the original selection under the write lock so a concurrent revocation,
    // expired invitation or participant change takes effect before any mutation.
    private SqliteTransaction BeginAuthorized(SqliteConnection db, Func<SqliteTransaction?, PairTarget> select,
        out PairTarget target, CancellationToken token = default)
    {
        token.ThrowIfCancellationRequested();
        target = select(null);
        Route[] routes = Routes(db, null, target);
        foreach (var route in routes)
            RequireEnabled(db, null, target.Scope, target.Root, route.Project);
        EnsureAllowedSet(target.Scope, target.Root, routes.Select(route => route.Project).ToArray(), token);
        token.ThrowIfCancellationRequested();
        var tx = db.BeginTransaction();
        try
        {
            if (owner != null)
            {
                VerifyOwner();
                VerifyLocalIdentity(db, tx);
            }
            if (select(tx) != target || !routes.SequenceEqual(Routes(db, tx, target)))
                throw new InvalidOperationException("The pairing changed during authorization. Try again.");
            foreach (var route in routes)
                RequireEnabled(db, tx, target.Scope, target.Root, route.Project);
            return tx;
        }
        catch
        {
            tx.Dispose();
            throw;
        }
    }

    private SqliteTransaction BeginMember(SqliteConnection db, string pair, string role, Guid chat,
        CancellationToken token = default)
    {
        PairTarget MemberTarget(SqliteTransaction? tx)
        {
            using var query = Sql(db, tx, """
                SELECT scope,scope_root,project,repository FROM pairing p JOIN member m ON m.pair=p.id
                WHERE p.id=$pair AND enabled=1 AND role=$role AND chat=$chat
                """, ("$pair",pair), ("$role",role), ("$chat",chat.ToString()));
            using var record = query.ExecuteReader();
            if (!record.Read()) throw new InvalidOperationException("Join an enabled pairing in VAW Setup.");
            return new(pair, record.GetString(0), record.GetString(1), record.GetString(2), record.GetString(3));
        }
        var tx = BeginAuthorized(db, MemberTarget, out _, token);
        try
        {
            CheckLifecycle(db, tx, pair);
            using var update = Sql(db, tx, "UPDATE member SET seen=$now WHERE pair=$pair AND role=$role",
                ("$now",Now()), ("$pair",pair), ("$role",role));
            update.ExecuteNonQuery();
            return tx;
        }
        catch
        {
            tx.Dispose();
            throw;
        }
    }

    private static void RequireEnabled(SqliteConnection db, SqliteTransaction? tx, string scope, string root, string project)
    {
        if (!BridgeEnabled(db, tx, scope, root, project))
            throw new InvalidOperationException("Enable the Claude and Codex bridge for this repository in VAW Setup.");
    }

    private static bool BridgeEnabled(SqliteConnection db, SqliteTransaction? tx, string scope, string root, string? project)
    {
        using var command = Sql(db, tx, """
            SELECT 1 FROM bridge_scope WHERE scope=$scope AND root=$root COLLATE NOCASE AND enabled=1
            AND NOT EXISTS(SELECT 1 FROM bridge_scope WHERE scope=$scope AND root=$root COLLATE NOCASE AND enabled=0)
            AND NOT EXISTS(SELECT 1 FROM bridge_member WHERE scope=$scope AND root=$root COLLATE NOCASE
                AND project=$project COLLATE NOCASE AND enabled=0)
            AND NOT EXISTS(SELECT 1 FROM bridge_scope WHERE root=$project COLLATE NOCASE AND enabled=0 AND scope<>$scope)
            """, ("$scope",scope), ("$root",root), ("$project",(object?)project ?? DBNull.Value));
        return command.ExecuteScalar() is not null;
    }

    internal static async Task<string> ReadGitAsync(string folder, string field, CancellationToken token)
    {
        var start = new ProcessStartInfo("git")
        {
            WorkingDirectory=folder, UseShellExecute=false, CreateNoWindow=true,
            RedirectStandardInput=true, RedirectStandardOutput=true, RedirectStandardError=true,
            ArgumentList = { "rev-parse", "--path-format=absolute", field }
        };
        PrepareGitEnvironment(start);
        token.ThrowIfCancellationRequested();
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(TimeSpan.FromSeconds(15));
        using var process = Process.Start(start) ?? throw new InvalidOperationException("Git is unavailable.");
        process.StandardInput.Close();
        var output = process.StandardOutput.ReadToEndAsync(deadline.Token);
        var error = process.StandardError.ReadToEndAsync(deadline.Token);
        try { await Task.WhenAll(output, error, process.WaitForExitAsync(deadline.Token)).WaitAsync(deadline.Token); }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        {
            throw new InvalidOperationException("Git checkout verification timed out.");
        }
        finally { StopVerifier(process); }
        if (process.ExitCode != 0 || !Path.IsPathFullyQualified((await output).Trim()))
            throw new InvalidOperationException("Git could not verify the selected checkout.");
        return Path.TrimEndingDirectorySeparator(Path.GetFullPath((await output).Trim()));
    }

    private static void Prune(SqliteConnection db)
    {
        PruneActivity(db);
        using var command = Sql(db, null, """
            UPDATE message SET answer=NULL WHERE answer IS NOT NULL AND collected IS NOT NULL
                AND julianday('now') - julianday(collected) > 1.0/24
                AND (SELECT keep_text FROM pairing WHERE id=message.pair)=0;
            DELETE FROM message WHERE
                (replied IS NOT NULL OR (SELECT enabled FROM pairing WHERE id=message.pair)=0)
                AND julianday('now') - julianday(COALESCE(collected,replied,queued)) > (SELECT days FROM pairing WHERE id=message.pair);
            DELETE FROM bridge_error WHERE julianday('now') - julianday(time) > (SELECT days FROM pairing WHERE id=bridge_error.pair);
            """);
        command.ExecuteNonQuery();
        if (!HasDesktopTables(db)) return;
        using var desktop = Sql(db, null, """
            DELETE FROM desktop_probe WHERE NOT EXISTS(SELECT 1 FROM message m WHERE m.id=desktop_probe.request);
            DELETE FROM desktop_link WHERE EXISTS(SELECT 1 FROM pairing p WHERE p.id=desktop_link.pair AND (
                p.enabled=0 OR (p.invite_until<$now AND NOT EXISTS(SELECT 1 FROM member m WHERE m.pair=p.id AND m.role='claude'))));
            """, ("$now",Now()));
        desktop.ExecuteNonQuery();
    }

    private static void CheckText(Guid request, string text)
    {
        if (request == Guid.Empty || string.IsNullOrWhiteSpace(text) || text.Length > 32000)
            throw new InvalidOperationException("Use a request UUID and a message of up to 32,000 characters.");
    }

    private static string? GetText(SqliteDataReader record, int index) => record.IsDBNull(index) ? null : record.GetString(index);
    private static string Now() => When(DateTimeOffset.UtcNow);
    private static string When(DateTimeOffset time) => time.ToString("O", CultureInfo.InvariantCulture);
    private static string Hash(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));

    private static SqliteCommand Sql(SqliteConnection db, SqliteTransaction? tx, string statement,
        params (string Key, object Value)[] parameters)
    {
        var command = db.CreateCommand();
        command.Transaction = tx;
        command.CommandText = statement;
        foreach (var (key, value) in parameters)
            command.Parameters.AddWithValue(key, value);
        return command;
    }
}
