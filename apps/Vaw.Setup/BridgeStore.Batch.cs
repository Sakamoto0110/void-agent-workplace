using System.IO;
using Microsoft.Data.Sqlite;
using Vaw.Setup;

namespace Vaw.Bridge;

internal enum PairAction { End, Remove, Ping }
internal sealed record PairBatchResult(int Completed, string[] FailedIds);

internal sealed partial class BridgeStore
{
    internal static string BatchStatus(Pairing pair) => BridgePresence.Inactive(pair) ??
        BridgePresence.Summary(pair.Codex != null, pair.CodexListening, pair.Claude != null, pair.ClaudeListening);

    internal static bool Eligible(Pairing pair, PairAction action) => !pair.Starting && action switch
    {
        PairAction.Remove => (pair.Closed || pair.Unavailable) && !pair.CodexListening && !pair.ClaudeListening,
        PairAction.End => !pair.Closed && !pair.Unavailable,
        PairAction.Ping => pair.Enabled && pair.Claude != null && BridgePresence.Inactive(pair) == null,
        _ => false
    };

    internal async Task<PairBatchResult> ApplyPairBatchAsync(string scope, string root, IReadOnlyList<Pairing> selection,
        PairAction action, IProgress<int>? progress, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        // Capture the actual selection before returning control to the dispatcher.
        var pairs = selection.Select(pair => pair with { Projects = pair.Projects.ToArray() }).ToArray();
        if (pairs.Length == 0 || pairs.Select(pair => pair.Id).Distinct().Count() != pairs.Length ||
            pairs.Any(pair => pair.Scope != scope || !Eligible(pair, action) ||
                BatchStatus(pair) != BatchStatus(pairs[0])))
            throw new InvalidOperationException("Select distinct pairings in this installation with the same status.");

        return await Task.Run(() =>
        {
            var failures = new List<string>();
            int processed = 0;
            foreach (var pair in pairs)
            {
                token.ThrowIfCancellationRequested();
                try { ApplyBatchRow(scope, root, pair, action, token); }
                catch (Exception e) when (e is InvalidOperationException or SqliteException or IOException
                    or UnauthorizedAccessException or ArgumentException or FormatException or TimeoutException)
                {
                    failures.Add(pair.Id);
                }
                progress?.Report(++processed);
            }
            return new PairBatchResult(processed - failures.Count, failures.ToArray());
        }, token).ConfigureAwait(false);
    }

    private void ApplyBatchRow(string scope, string root, Pairing pair, PairAction action, CancellationToken token)
    {
        // The probe's own authorization revalidates the policy. Closing a blocked
        // pair remains possible, but only while the displayed status still matches.
        bool allowed = true;
        if (action != PairAction.Ping && !pair.Closed && !pair.Expired)
        {
            try { EnsureAllowedSet(scope, root, pair.Projects.ToArray(), token); }
            catch (Exception error) when (error is InvalidOperationException or IOException or UnauthorizedAccessException)
            {
                allowed = false;
            }
        }
        token.ThrowIfCancellationRequested();
        void Verify(SqliteConnection db, SqliteTransaction tx) =>
            CheckBatchRow(db, tx, scope, root, pair, allowed);
        if (action == PairAction.Remove)
        {
            RemovePairingCore(scope, root, pair, Verify, token);
            return;
        }
        if (action == PairAction.Ping)
        {
            RequireAvailable(scope, root, pair.Id);
            QueueDesktopProbeCore(scope, root, pair.Id, null, Verify, token);
            return;
        }
        if (pair.Enabled && DisplaySessions([pair], refresh: true)[0].Unavailable)
            throw new InvalidOperationException("One of the selected chats is now unavailable.");
        using var db = Open();
        using var tx = db.BeginTransaction();
        Verify(db, tx);
        ClosePair(db, tx, scope, pair.Id);
        token.ThrowIfCancellationRequested();
        tx.Commit();
    }

    // All three mutation paths run this under their own SQLite write lock.
    // A routine heartbeat may advance seen timestamps without changing a join.
    private static void CheckBatchRow(SqliteConnection db, SqliteTransaction tx, string scope, string root,
        Pairing pair, bool allowed)
    {
        static InvalidOperationException Changed() => new("The selected pairing changed.");
        bool removals = HasTable(db, tx, "pairing_removal");
        using var command = Sql(db, tx, $"""
            SELECT p.project,p.repository,p.enabled,p.invite_until,p.keep_text,p.days,
                   c.chat,c.checkout,a.chat,a.checkout
            FROM pairing p
            LEFT JOIN member c ON c.pair=p.id AND c.role='codex'
            LEFT JOIN member a ON a.pair=p.id AND a.role='claude'
            WHERE p.id=$id AND p.scope=$scope AND p.scope_root=$root COLLATE NOCASE
                {(removals ? "AND NOT EXISTS(SELECT 1 FROM pairing_removal WHERE pair=p.id)" : "")}
            """, ("$id",pair.Id), ("$scope",scope), ("$root",root));
        using (var row = command.ExecuteReader())
        {
            if (!row.Read() || !PathComparer.Equals(row.GetString(0), pair.Project) ||
                row.GetString(1) != pair.Repository || row.GetBoolean(2) == pair.Closed ||
                row.GetString(3) != pair.InviteUntil || row.GetBoolean(4) != pair.KeepText || row.GetInt32(5) != pair.Days ||
                GetText(row, 6) != pair.Codex || !PathComparer.Equals(GetText(row, 7), pair.CodexCheckout) ||
                GetText(row, 8) != pair.Claude || !PathComparer.Equals(GetText(row, 9), pair.ClaudeCheckout))
                throw Changed();
        }
        var projects = Routes(db, tx, new(pair.Id, scope, root, pair.Project, pair.Repository))
            .Select(route => route.Project).ToArray();
        bool enabled = !pair.Closed && !pair.Expired && allowed &&
            projects.All(project => BridgeEnabled(db, tx, scope, root, project));
        if (!projects.SequenceEqual(pair.Projects, PathComparer) || Starting(db, tx, pair.Id) ||
            (!pair.Closed && InvitationExpired(db, tx, pair.Id)) != pair.Expired ||
            enabled != (pair.Enabled || pair.Unavailable) ||
            Listening(db, tx, pair.Id, "codex") != pair.CodexListening ||
            Listening(db, tx, pair.Id, "claude") != pair.ClaudeListening)
            throw Changed();
    }
}
