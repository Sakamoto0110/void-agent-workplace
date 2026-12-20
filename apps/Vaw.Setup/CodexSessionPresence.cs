using System.IO;
using Microsoft.Data.Sqlite;

namespace Vaw.Setup;

internal static class CodexSessionPresence
{
    // A missing local entry says nothing about server-side deletion. This is a
    // display hint for known launch receipts, never authority to revoke a pair.
    internal static bool? Present(Guid thread)
    {
        if (thread == Guid.Empty) return null;
        var home = Environment.GetEnvironmentVariable("CODEX_HOME") ??
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
        if (!Path.IsPathFullyQualified(home)) return null;

        // Archived chats remain in threads and must count as present.
        var state = Contains(Path.Combine(home, "state_5.sqlite"), thread, """
            SELECT EXISTS(SELECT 1 FROM threads WHERE id=$id)
            WHERE EXISTS(SELECT 1 FROM threads)
            """);
        if (state == true) return true;
        var catalog = Contains(Path.Combine(home, "sqlite", "codex.db"), thread, """
            SELECT EXISTS(SELECT 1 FROM local_thread_catalog WHERE host_id='local' AND thread_id=$id)
            FROM local_thread_catalog_hosts h JOIN local_thread_catalog_sync_state s USING(host_id)
            WHERE h.host_id='local' AND h.host_kind='local' AND s.initial_build_complete=1
                AND EXISTS(SELECT 1 FROM local_thread_catalog WHERE host_id='local')
            """);
        if (catalog == true) return true;
        return state == false && catalog == false ? false : null;
    }

    private static bool? Contains(string file, Guid thread, string sql)
    {
        try
        {
            var path = new FileInfo(file);
            if (!path.Exists || path.Attributes.HasFlag(FileAttributes.ReparsePoint)) return null;
            for (var part = path.Directory; part != null; part = part.Parent)
                if (!part.Exists || part.Attributes.HasFlag(FileAttributes.ReparsePoint)) return null;
            using var db = new SqliteConnection(new SqliteConnectionStringBuilder
            {
                DataSource = path.FullName, Mode = SqliteOpenMode.ReadOnly, Pooling = false, DefaultTimeout = 1
            }.ToString());
            db.Open();
            using var query = db.CreateCommand();
            query.CommandText = sql;
            query.Parameters.AddWithValue("$id", thread.ToString("D"));
            return query.ExecuteScalar() is long found ? found != 0 : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SqliteException
            or ArgumentException or NotSupportedException or InvalidOperationException or System.Security.SecurityException)
        {
            return null;
        }
    }
}
