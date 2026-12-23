using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

// The script resolves this binding from the registered owner and its direct
// members. A documentation namespace is neither required nor sufficient.
public sealed record ArtifactProject(string Id, string Root, string GovernanceId);

public sealed partial class DataStore
{
    private static void InitializeArtifactLedger(SqliteConnection db, SqliteTransaction tx) =>
        db.Exec("""
            CREATE TABLE artifact_events(
                sequence INTEGER PRIMARY KEY, event_id TEXT NOT NULL UNIQUE,
                installation TEXT NOT NULL, project TEXT NOT NULL, governance_id TEXT NOT NULL,
                artifact_id TEXT NOT NULL, path TEXT NOT NULL, folder_identity TEXT NOT NULL,
                category TEXT NOT NULL, event TEXT NOT NULL, recorded_at INTEGER NOT NULL,
                details TEXT NOT NULL CHECK(json_valid(details))) STRICT;
            CREATE INDEX artifact_history ON artifact_events(artifact_id,sequence);
            CREATE INDEX artifact_project ON artifact_events(project,governance_id,sequence);
            CREATE VIEW artifact_latest AS
                SELECT * FROM artifact_events WHERE sequence IN (
                    SELECT max(sequence) FROM artifact_events GROUP BY artifact_id);
            """, tx);

    internal static bool HasArtifactLedger(SqliteConnection db, SqliteTransaction? tx = null) =>
        db.Value("""
            SELECT count(*) FROM sqlite_schema WHERE
                (name='artifact_events' AND type='table') OR (name='artifact_latest' AND type='view')
            """, tx) switch {
            "0" => false, "2" => true,
            _ => throw new InvalidDataException("Incomplete artifact ledger. Recover the verified local store.")
        };

    private static void VerifyArtifactLedger(SqliteConnection db, InstanceDefinition spec)
    {
        if (!HasArtifactLedger(db)) return; // Pre-extension local v3.
        if (db.Value("SELECT 1 FROM artifact_events WHERE installation<>$p0 LIMIT 1", null, spec.Id) != null)
            throw new InvalidDataException("Foreign artifact history in local instance.");
        db.Exec("""
            SELECT sequence,event_id,installation,project,governance_id,artifact_id,path,folder_identity,
                   category,event,recorded_at,details FROM artifact_events LIMIT 0;
            SELECT artifact_id,event FROM artifact_latest LIMIT 0;
            """);
    }

    // Canonicalize object keys, including nested use and dependency metadata.
    // Reordering a map during retry must not create a second event.
    private static void WriteCanonical(Utf8JsonWriter output, JsonElement value)
    {
        if (value.ValueKind == JsonValueKind.Object)
        {
            output.WriteStartObject();
            foreach (var field in value.EnumerateObject().OrderBy(f => f.Name, StringComparer.Ordinal))
            {
                output.WritePropertyName(field.Name);
                WriteCanonical(output, field.Value);
            }
            output.WriteEndObject();
        }
        else if (value.ValueKind == JsonValueKind.Array)
        {
            output.WriteStartArray();
            foreach (var item in value.EnumerateArray()) WriteCanonical(output, item);
            output.WriteEndArray();
        }
        else value.WriteTo(output);
    }

    // Local append-only evidence. No statement here grants permission to delete.
    public static object RecordArtifact(string directory, InstanceDefinition definition,
        ArtifactProject project, JsonElement entry)
    {
        if (definition.Kind == "global" || entry.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException("A local artifact event is required.");
        CheckId(project.Id);
        var owner = Path.GetDirectoryName(Path.GetDirectoryName(RecoveryFiles.Folder(directory)))!;
        string root = RecoveryFiles.Folder(project.Root);
        var same = StringComparer.OrdinalIgnoreCase;
        if (!Guid.TryParseExact(project.GovernanceId, "N", out var origin) || origin == Guid.Empty ||
            !(same.Equals(owner, root) && definition.Id == project.Id ||
              definition.Kind == "workspace" && definition.Id != project.Id &&
              same.Equals(owner, Path.GetDirectoryName(root)) && !same.Equals(Path.GetFileName(root), ".governance")))
            throw new InvalidDataException("Artifact project does not belong to the selected owner.");
        string Field(string name)
        {
            if (!entry.TryGetProperty(name, out var prop) || prop.ValueKind != JsonValueKind.String ||
                prop.GetString() is not string value || string.IsNullOrWhiteSpace(value) || value.Contains('\0'))
                throw new InvalidDataException($"Missing artifact field '{name}'.");
            return value;
        }
        string artifact = Field("artifactId"), kind = Field("event"), category = Field("category");
        string identity = Field("folderIdentity"), path = Field("path");
        Field("by");
        Field("task");
        Field("purpose");
        if (!Guid.TryParseExact(artifact, "N", out var key) || key == Guid.Empty || key.ToString("N") != artifact ||
            !Path.IsPathFullyQualified(path) || !same.Equals(Path.GetFullPath(path), path) ||
            !path.StartsWith(root + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ||
            kind is not ("registered" or "used" or "released" or "closed" or "retained" or "removing" or
                "removed" or "failed" or "recovered") ||
            category.ToLowerInvariant() is not ("temporary" or "intermediate" or "incremental" or
                "evidence" or "recovery" or "persistent"))
            throw new InvalidDataException("Invalid artifact identity, path, class or event.");

        using var buffer = new MemoryStream();
        using (var writer = new Utf8JsonWriter(buffer)) WriteCanonical(writer, entry);
        if (buffer.Length > 1024 * 1024) throw new InvalidDataException("Oversized artifact event.");
        string body = Encoding.UTF8.GetString(buffer.GetBuffer(), 0, (int)buffer.Length);
        string id = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(
            $"{definition.Id}\0{project.Id}\0{project.GovernanceId}\0{body}")));
        using var store = OpenLocal(directory, definition);
        using var tx = store.Db.BeginTransaction();
        if (definition.BridgeId != null && store.Db.Value("""
            SELECT 1 FROM bridge_identity WHERE installation=$p0 AND scope=$p1 AND kind=$p2 AND version=1
                AND (SELECT count(*) FROM bridge_identity)=1
            """, tx, definition.BridgeId, definition.Id, definition.Kind) != "1")
            throw new InvalidDataException("Artifact history requires the registered local Bridge identity.");
        if (!HasArtifactLedger(store.Db, tx))
            throw new InvalidDataException("Run Update-Instance.ps1 on the local owner before enabling artifact history.");
        if (store.Db.Value("""
            SELECT 1 FROM artifact_events WHERE artifact_id=$p0 AND
              (project<>$p1 OR governance_id<>$p2 OR path<>$p3 OR folder_identity<>$p4 OR category<>$p5)
            LIMIT 1
            """, tx, artifact, project.Id, project.GovernanceId, path, identity, category) != null)
            throw new InvalidDataException("Artifact identity changed since the first recorded event.");
        int written = store.Db.Exec("""
            INSERT INTO artifact_events(event_id,installation,project,governance_id,artifact_id,path,
                folder_identity,category,event,recorded_at,details)
            VALUES($p0,$p1,$p2,$p3,$p4,$p5,$p6,$p7,$p8,$p9,$p10)
            ON CONFLICT(event_id) DO NOTHING
            """, tx, id, definition.Id, project.Id, project.GovernanceId, artifact, path, identity,
            category, kind, store.Now, body);
        tx.Commit();
        return new { eventId = id, inserted = written == 1 };
    }
}
