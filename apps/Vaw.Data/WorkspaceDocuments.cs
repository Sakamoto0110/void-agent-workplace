using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public sealed partial class DataStore
{
    // An installation which predates document tracking may already have a
    // queue, a Bridge and an artifact ledger. Keep those original bindings
    // immutable. The additional roster lives only in the local projection.
    private const string PackTable = "doc_workspace_scope";

    private static bool HasPack(SqliteConnection db, SqliteTransaction? tx) =>
        db.Value("SELECT 1 FROM sqlite_schema WHERE type='table' AND name=$p0", tx, PackTable) != null;

    private static void VerifyPack(SqliteConnection db, SqliteTransaction? tx, InstanceDefinition definition)
    {
        if (definition.WorkspaceDocuments.Length == 0)
            throw new InvalidDataException("Missing registered workspace document roots.");
        using var command = db.Cmd("SELECT scope,repository,root FROM doc_workspace_scope ORDER BY scope COLLATE BINARY", tx);
        using var rows = command.ExecuteReader();
        foreach (var expected in definition.WorkspaceDocuments.OrderBy(s => s.Id, StringComparer.Ordinal))
            if (!rows.Read() || rows.GetString(0) != expected.Id || rows.GetString(1) != expected.Repository ||
                !StringComparer.OrdinalIgnoreCase.Equals(rows.GetString(2), expected.Root))
                throw new InvalidDataException("Workspace document registration has changed.");
        if (rows.Read()) throw new InvalidDataException("Unexpected workspace document registration.");
    }

    internal void EnrollDocuments(SqliteTransaction tx, IReadOnlyList<SearchScope> selection)
    {
        if (managed == null || managed.WorkspaceDocuments.Length == 0 ||
            selection.Count != managed.WorkspaceDocuments.Length ||
            selection.Any(s => s.ReviewedHashes == null || s.Optional))
            throw new InvalidOperationException("Enrollment requires a complete reviewed workspace pack.");
        CheckDocumentIdentity(tx);
        if (HasPack(Db, tx)) throw new InvalidOperationException("Already enrolled. Run a regular refresh.");
        if (Db.Value("SELECT 1 FROM sqlite_schema WHERE name='doc_inventory'", tx) != null)
            throw new InvalidOperationException("Review the existing projection before enrollment.");
        Db.Exec("""
            CREATE TABLE doc_workspace_scope(
                scope TEXT PRIMARY KEY COLLATE NOCASE, repository TEXT NOT NULL,
                root TEXT NOT NULL UNIQUE COLLATE NOCASE) STRICT
            """, tx);
        foreach (var binding in managed.WorkspaceDocuments)
            Db.Exec("INSERT INTO doc_workspace_scope VALUES($p0,$p1,$p2)", tx, binding.Id, binding.Repository, binding.Root);
    }

    internal string DocumentRoster(SqliteTransaction tx)
    {
        if (managed == null) throw new InvalidDataException("Document access requires a managed installation.");
        if (managed.WorkspaceDocuments.Length == 0) return "document_scopes";
        if (!HasPack(Db, tx)) throw new InvalidOperationException("Review the pack and explicitly enroll the workspace.");
        VerifyPack(Db, tx, managed);
        return PackTable;
    }
}
