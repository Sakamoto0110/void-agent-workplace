using Microsoft.Data.Sqlite;

namespace Vaw.Data;

// The caller decides which sources are currently authorized. A durable binding
// bounds that selection but never grants access on its own. Check it in the same
// transaction as the projection and before opening any source file.
internal static class DocumentAccess
{
    internal static SearchScope[] Check(SqliteConnection db, SqliteTransaction tx,
        IReadOnlyList<SearchScope> authorized, DataStore? store = null)
    {
        var selected = authorized.ToArray();
        store?.CheckDocumentIdentity(tx);
        string? schema = db.Value("PRAGMA user_version", tx);
        if (schema is "1" or "2")
        {
            // Legacy DataLab projections use an ownerless scratch store or a
            // single matching namespace. Managed instances never use this rule.
            string? owner = db.Value("SELECT owner FROM store_meta WHERE singleton=1 AND owner IS NOT NULL", tx);
            string? id = db.Value("SELECT id FROM store_meta WHERE singleton=1 AND (SELECT count(*) FROM store_meta)=1", tx);
            if (id == null || store != null && (id != store.StoreId || owner != store.Owner) ||
                db.Value("SELECT 1 FROM sqlite_schema WHERE name='instance_meta'", tx) != null ||
                owner != null && selected.Any(scope => scope.Id != owner))
                throw new InvalidDataException("The document scope does not match this laboratory store.");
            return selected;
        }

        if (schema != "3" || store?.Owner == null)
            throw new InvalidDataException("Documentation requires a local project or workspace instance.");

        var roster = store.DocumentRoster(tx, selected);
        foreach (var scope in selected)
        {
            string? root = db.Value($"""
                SELECT root FROM {roster} WHERE scope COLLATE BINARY=$p0 AND repository=$p1
                """, tx, scope.Id, scope.Repository);
            if (root == null || !Path.IsPathFullyQualified(scope.Root) ||
                !string.Equals(root, Path.TrimEndingDirectorySeparator(Path.GetFullPath(scope.Root)),
                    StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("The document scope, repository or root does not match this installation.");
            if (scope.CommittedSources != null) ReviewedManifest.CheckCommit(scope.Root, scope.Revision);
        }
        return selected;
    }
}
