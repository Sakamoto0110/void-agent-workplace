using System.Diagnostics;
using System.IO;
using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

internal sealed partial class BridgeStore
{
    // A saved role is a durable join. A listener is one outstanding wait, not
    // the lifetime of a chat or of the shared MCP server process.
    private const int LeaseSeconds = 6;

    private SqliteConnection OpenTraffic()
    {
        var db = Open();
        try
        {
            // Enforce retention even when Setup is never opened. Run before
            // the request transaction so an expired replay cannot undo pruning.
            Prune(db);
            return db;
        }
        catch
        {
            db.Dispose();
            throw;
        }
    }

    private static bool HasTable(SqliteConnection db, SqliteTransaction? tx, string name)
    {
        using var command = Sql(db, tx, "SELECT 1 FROM sqlite_master WHERE type='table' AND name=$name", ("$name",name));
        return command.ExecuteScalar() != null;
    }

    private static bool Starting(SqliteConnection db, SqliteTransaction? tx, string pair)
    {
        if (!HasTable(db, tx, "pending_launch")) return false;
        using var busy = Sql(db, tx, "SELECT 1 FROM pending_launch WHERE pair=$pair", ("$pair",pair));
        return busy.ExecuteScalar() != null;
    }

    private static bool InvitationExpired(SqliteConnection db, SqliteTransaction? tx, string pair)
    {
        // A completed join survives invitation expiry. An existing Desktop
        // conversation can also keep answering Setup probes without a Codex chat.
        using var status = Sql(db, tx, """
            SELECT 1 FROM pairing p WHERE id=$pair AND invite_until <= $now
                AND (SELECT count(*) FROM member WHERE pair=p.id AND role IN ('codex','claude')) < 2
            """, ("$pair",pair), ("$now",Now()));
        if (status.ExecuteScalar() == null) return false;
        if (!HasDesktopTables(db, tx)) return true;
        using var linked = Sql(db, tx, """
            SELECT 1 FROM desktop_link d JOIN member m ON d.pair=m.pair AND d.chat=m.chat
            WHERE d.pair=$pair AND m.role='claude'
            """, ("$pair",pair));
        return linked.ExecuteScalar() == null;
    }

    private static void CheckLifecycle(SqliteConnection db, SqliteTransaction tx, string pair, bool joining = false)
    {
        if (InvitationExpired(db, tx, pair))
            throw new InvalidOperationException("The incomplete invitation expired. Create a new one in VAW Setup.");
        if (!Starting(db, tx, pair)) return;
        using var check = Sql(db, tx, "SELECT 1 FROM pairing WHERE id=$pair AND invite_until>$now",
            ("$pair",pair), ("$now",Now()));
        if (!joining || check.ExecuteScalar() == null)
            throw new InvalidOperationException("This chat launch has not been confirmed by VAW Setup.");
    }

    private static void PruneActivity(SqliteConnection db)
    {
        if (HasTable(db, null, "pending_launch"))
        {
            using var expire = Sql(db, null, """
                UPDATE pairing SET enabled=0,invite_hash=NULL WHERE invite_until<=$now
                    AND id IN (SELECT pair FROM pending_launch);
                DELETE FROM pending_launch WHERE NOT EXISTS(
                    SELECT 1 FROM pairing WHERE id=pending_launch.pair AND enabled=1);
                """, ("$now",Now()));
            expire.ExecuteNonQuery();
        }
        if (!HasTable(db, null, "bridge_listener")) return;
        using var stale = Sql(db, null, """
            DELETE FROM bridge_listener WHERE expires<=$now OR NOT EXISTS(
                SELECT 1 FROM pairing WHERE id=bridge_listener.pair AND enabled=1)
            """, ("$now",Now()));
        stale.ExecuteNonQuery();
    }

    private static void ClearActivity(SqliteConnection db, SqliteTransaction tx, string pair, string? scope = null)
    {
        using var closed = Sql(db, tx, "SELECT 1 FROM pairing WHERE id=$pair AND enabled=0 AND ($scope IS NULL OR scope=$scope)",
            ("$pair",pair), ("$scope",(object?)scope ?? DBNull.Value));
        if (closed.ExecuteScalar() == null) return;
        foreach (string table in new[] { "bridge_listener", "pending_launch", "desktop_link" })
        {
            if (!HasTable(db, tx, table)) continue;
            using var clear = Sql(db, tx, $"DELETE FROM {table} WHERE pair=$pair", ("$pair",pair));
            clear.ExecuteNonQuery();
        }
    }

    private static bool Listening(SqliteConnection db, SqliteTransaction? tx, string pair, string role)
    {
        if (!HasTable(db, tx, "bridge_listener")) return false;
        using var active = Sql(db, tx, """
            SELECT 1 FROM bridge_listener l JOIN member m ON m.pair=l.pair AND m.role=l.role AND m.chat=l.chat
            WHERE l.pair=$pair AND l.role=$role AND l.expires>$now AND l.expires<=$limit
            """, ("$pair",pair), ("$role",role), ("$now",Now()),
            ("$limit",When(DateTimeOffset.UtcNow.AddSeconds(LeaseSeconds))));
        return active.ExecuteScalar() != null;
    }

    public Task<BridgeResponse> AskAsync(string pair, string role, Guid chat, Guid request, string text,
        int waitSeconds, CancellationToken cancellationToken)
    {
        CheckText(request, text);
        return WaitCoreAsync(pair, role, chat, request, text, waitSeconds, cancellationToken);
    }

    public Task<BridgeResponse> WaitAsync(string pair, string role, Guid chat, Guid? request,
        int waitSeconds, CancellationToken cancellationToken) =>
        WaitCoreAsync(pair, role, chat, request, null, waitSeconds, cancellationToken);

    private async Task<BridgeResponse> WaitCoreAsync(string pair, string role, Guid chat, Guid? request,
        string? outgoing, int waitSeconds, CancellationToken cancellationToken)
    {
        if (waitSeconds is < 0 or > 45) throw new ArgumentOutOfRangeException(nameof(waitSeconds));
        var timer = Stopwatch.StartNew();
        var duration = TimeSpan.FromSeconds(waitSeconds);
        string listener = Guid.NewGuid().ToString("N");
        bool registered = false;
        try
        {
            // Poll is the only code path allowed to read or acknowledge a body.
            // Always reauthorize delivery, including a wake-up after suspension.
            var next = PollCore(pair, role, chat, request, outgoing, cancellationToken);
            var checkedAt = timer.Elapsed;
            var renewAt = TimeSpan.Zero;
            while (next.State is "idle" or "pending" && timer.Elapsed < duration)
            {
                cancellationToken.ThrowIfCancellationRequested();
                bool renew = timer.Elapsed >= renewAt;
                bool ready = CheckQueue(pair, role, chat, request, renew ? listener : null, cancellationToken);
                if (renew)
                {
                    registered = true;
                    renewAt = timer.Elapsed + TimeSpan.FromSeconds(2);
                }
                if (ready || timer.Elapsed - checkedAt >= TimeSpan.FromSeconds(10))
                {
                    var budget = duration - timer.Elapsed;
                    if (budget <= TimeSpan.Zero) break;
                    using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
                    deadline.CancelAfter(budget);
                    var check = Task.Run(() => Poll(pair, role, chat, request, deadline.Token), deadline.Token);
                    try
                    {
                        // Keep the listener visible while PowerShell checks a large
                        // workspace. Never leave the verification running on return.
                        while (!check.IsCompleted)
                        {
                            await Task.WhenAny(check, Task.Delay(TimeSpan.FromSeconds(2), deadline.Token)).ConfigureAwait(false);
                            if (check.IsCompleted || deadline.IsCancellationRequested) break;
                            CheckQueue(pair, role, chat, request, listener, deadline.Token);
                            renewAt = timer.Elapsed + TimeSpan.FromSeconds(2);
                        }
                        next = await check.ConfigureAwait(false);
                    }
                    catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested && deadline.IsCancellationRequested)
                    {
                        break;
                    }
                    finally
                    {
                        deadline.Cancel();
                        await ((Task)check).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
                    }
                    checkedAt = timer.Elapsed;
                    if (next.State is not ("idle" or "pending")) break;
                }
                var remaining = duration - timer.Elapsed;
                if (remaining <= TimeSpan.Zero) break;
                await Task.Delay(remaining < TimeSpan.FromMilliseconds(500) ? remaining : TimeSpan.FromMilliseconds(500),
                    cancellationToken).ConfigureAwait(false);
            }
            cancellationToken.ThrowIfCancellationRequested();
            return next;
        }
        finally
        {
            if (registered) ReleaseListener(listener);
        }
    }

    // Idle checks see only readiness, membership and the enabled bits. No
    // credential, grant, transaction or open handle survives across delays.
    private bool CheckQueue(string pair, string role, Guid chat, Guid? request, string? listener, CancellationToken token)
    {
        using var db = Open();
        using var tx = db.BeginTransaction(deferred: listener == null);
        PairTarget target;
        using (var query = Sql(db, tx, """
            SELECT p.scope,p.scope_root,p.project,p.repository FROM pairing p JOIN member m ON m.pair=p.id
            WHERE p.id=$pair AND p.enabled=1 AND m.role=$role AND m.chat=$chat
            """, ("$pair",pair), ("$role",role), ("$chat",chat.ToString())))
        using (var row = query.ExecuteReader())
        {
            if (!row.Read()) throw new InvalidOperationException("The pairing is no longer active.");
            target = new(pair, row.GetString(0), row.GetString(1), row.GetString(2), row.GetString(3));
        }
        CheckLifecycle(db, tx, pair);
        foreach (var route in Routes(db, tx, target))
            RequireEnabled(db, tx, target.Scope, target.Root, route.Project);
        if (listener != null)
        {
            using var lease = Sql(db, tx, """
                CREATE TABLE IF NOT EXISTS bridge_listener(
                    id TEXT PRIMARY KEY,pair TEXT NOT NULL,role TEXT NOT NULL,chat TEXT NOT NULL,expires TEXT NOT NULL);
                INSERT INTO bridge_listener(id,pair,role,chat,expires) VALUES($id,$pair,$role,$chat,$expires)
                ON CONFLICT(id) DO UPDATE SET expires=excluded.expires;
                """, ("$id",listener), ("$pair",pair), ("$role",role), ("$chat",chat.ToString()),
                ("$expires",When(DateTimeOffset.UtcNow.AddSeconds(LeaseSeconds))));
            lease.ExecuteNonQuery();
        }
        using var probe = Sql(db, tx, """
            SELECT 1 FROM message WHERE pair=$pair AND
                ((sender<>$role AND replied IS NULL) OR (sender=$role AND id=$request AND replied IS NOT NULL)) LIMIT 1
            """, ("$pair",pair), ("$role",role), ("$request",(object?)request?.ToString() ?? DBNull.Value));
        bool ready = probe.ExecuteScalar() != null;
        token.ThrowIfCancellationRequested();
        tx.Commit();
        return ready;
    }

    private void ReleaseListener(string listener)
    {
        try
        {
            using var db = Open();
            using var release = Sql(db, null, "DELETE FROM bridge_listener WHERE id=$id", ("$id",listener));
            release.CommandTimeout = 1;
            release.ExecuteNonQuery();
        }
        catch (Exception e) when (e is SqliteException or IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            // A crash, maintenance barrier or busy database leaves only the
            // bounded lease. Never overwrite the operation's result during cleanup.
        }
    }
}
