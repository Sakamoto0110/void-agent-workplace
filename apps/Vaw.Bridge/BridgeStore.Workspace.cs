using System.IO;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Bridge;

internal sealed partial class BridgeStore
{
    // An older server compares pairing.repository with an absolute Git common
    // directory. It must never mistake this shared channel for a single repo.
    private const string WorkspacePrefix = "vaw:workspace/1:";
    private sealed record Route(string Project, string Repository);
    private static readonly StringComparer PathComparer = OperatingSystem.IsWindows()
        ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;

    public Task<Invitation> CreateWorkspacePairAsync(string scope, string scopeRoot,
        IReadOnlyList<string> projectRoots, bool keepText, int days)
    {
        if (projectRoots.Count < 2)
            throw new InvalidOperationException("Select at least two repositories for a workspace pairing.");
        return CreateInvitationAsync(scope, scopeRoot, projectRoots.ToArray(), keepText, days);
    }

    private async Task<Invitation> CreateInvitationAsync(string scope, string scopeRoot,
        string[] projectRoots, bool keepText, int days, Action<SqliteConnection, SqliteTransaction, string>? onCreate = null,
        CancellationToken token = default)
    {
        if (projectRoots.Length == 0 || !Path.IsPathFullyQualified(scopeRoot))
            throw new InvalidOperationException("Choose a registered installation and at least one project.");
        if (days is < 1 or > 3650)
            throw new InvalidOperationException("Use a retention period from 1 to 3650 days.");
        var selected = new List<string>();
        foreach (string path in projectRoots)
        {
            token.ThrowIfCancellationRequested();
            if (!Path.IsPathFullyQualified(path)) throw new InvalidOperationException("Use an absolute project path.");
            string project = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
            if (projectRoots.Length > 1 && project.Equals(scopeRoot, PathComparison))
                throw new InvalidOperationException("Choose registered members of the workspace.");
            selected.Add(project);
        }
        if (selected.Distinct(PathComparer).Count() != selected.Count)
            throw new InvalidOperationException("Select each Git repository only once.");
        await Task.Run(() => EnsureAllowedSet(scope, scopeRoot, selected.ToArray(), token), token);
        var routes = new List<Route>();
        foreach (var project in selected)
        {
            string repository = await ReadGitAsync(project, "--git-common-dir", token);
            string top = await ReadGitAsync(project, "--show-toplevel", token);
            if (!top.Equals(project, PathComparison)) throw new InvalidOperationException("Select the Git repository root.");
            if (routes.Any(r => r.Project.Equals(project, PathComparison) || r.Repository.Equals(repository, PathComparison)))
                throw new InvalidOperationException("Select each Git repository only once.");
            routes.Add(new(project, repository));
        }
        var id = Guid.NewGuid().ToString("N");
        string code = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(16));
        bool workspace = routes.Count > 1;
        using var db = Open(create: true);
        using var tx = db.BeginTransaction();
        foreach (var route in routes) RequireEnabled(db, tx, scope, scopeRoot, route.Project);
        using var command = Sql(db, tx, """
            INSERT INTO pairing(id,scope,scope_root,project,repository,invite_hash,invite_until,keep_text,days)
            VALUES($id,$scope,$root,$project,$repository,$hash,$until,$keep,$days)
            """, ("$id",id), ("$scope",scope), ("$root",scopeRoot),
            ("$project",workspace ? scopeRoot : routes[0].Project),
            ("$repository",workspace ? WorkspaceKey(routes) : routes[0].Repository),
            ("$hash",Hash(code)), ("$until",When(DateTimeOffset.UtcNow.AddMinutes(15))), ("$keep",keepText), ("$days",days));
        command.ExecuteNonQuery();
        if (workspace)
        {
            using var schema = Sql(db, tx, """
                CREATE TABLE IF NOT EXISTS pairing_project(
                    pair TEXT NOT NULL, project TEXT NOT NULL, repository TEXT NOT NULL,
                    PRIMARY KEY(pair,project), UNIQUE(pair,repository))
                """);
            schema.ExecuteNonQuery();
            foreach (var route in routes)
            {
                using var add = Sql(db, tx, """
                    INSERT INTO pairing_project(pair,project,repository) VALUES($id,$project,$repository)
                    """, ("$id",id), ("$project",route.Project), ("$repository",route.Repository));
                add.ExecuteNonQuery();
            }
        }
        onCreate?.Invoke(db, tx, id);
        token.ThrowIfCancellationRequested();
        tx.Commit();
        return new(id, code);
    }

    private static string WorkspaceKey(IEnumerable<Route> routes) =>
        WorkspacePrefix + Hash(JsonSerializer.Serialize(routes.OrderBy(r => r.Project, StringComparer.Ordinal)));

    private static Route[] Routes(SqliteConnection db, SqliteTransaction? tx, PairTarget target)
    {
        if (!target.Repository.StartsWith(WorkspacePrefix, StringComparison.Ordinal))
            return [new(target.Project, target.Repository)];
        if (!HasTable(db, tx, "pairing_project"))
            throw new InvalidOperationException("The workspace pairing repository list is missing.");
        using var query = Sql(db, tx,
            "SELECT project,repository FROM pairing_project WHERE pair=$id ORDER BY project", ("$id",target.Pair));
        using var records = query.ExecuteReader();
        var routes = new List<Route>();
        while (records.Read()) routes.Add(new(records.GetString(0), records.GetString(1)));
        if (routes.Count < 2 || !target.Root.Equals(target.Project, PathComparison) ||
            WorkspaceKey(routes) != target.Repository)
            throw new InvalidOperationException("The workspace pairing no longer matches its selected repositories.");
        return routes.ToArray();
    }
}
