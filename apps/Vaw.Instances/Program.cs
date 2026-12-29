using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Vaw.Data;

Console.InputEncoding = Console.OutputEncoding = new UTF8Encoding(false);
var json = new JsonSerializerOptions(JsonSerializerDefaults.Web)
{
    UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
    AllowDuplicateProperties = false, RespectRequiredConstructorParameters = true,
    RespectNullableAnnotations = true
};
try
{
    var request = JsonSerializer.Deserialize<Request>(Console.In.ReadToEnd(), json)
        ?? throw new InvalidDataException("Expected a resolved instance plan on stdin.");
    var (action, directory, definition, backup, confirmation, preview, review, query, project, artifact, scope, recordId, full, enrollWorkspace, enrollProject) = request;
    if ((enrollWorkspace || enrollProject) && (action != "index" || full || enrollWorkspace == enrollProject ||
        (enrollWorkspace ? definition.WorkspaceDocuments : definition.ProjectDocuments).Length == 0))
        throw new InvalidDataException("Enrollment is a separate initial index action.");
    if (full && action != "index") throw new InvalidDataException("Full refresh requires the index action.");
    if ((action is "index" or "find" or "blocks" or "read-block") != (review != null) ||
        (action == "find") != (query != null) || (action == "read-block") != (scope != null) ||
        (action == "read-block") != (recordId != null))
        throw new InvalidDataException("Document operations require a review and the matching query or block selection.");
    object result;
    if (action == "artifact")
    {
        if (project == null || artifact == null || preview || confirmation != null || backup != null)
            throw new InvalidDataException("Expected an artifact event and registered project.");
        result = DataStore.RecordArtifact(directory, definition, project, artifact.Value);
    }
    else if (project != null || artifact != null)
        throw new InvalidDataException("Unexpected artifact arguments.");
    else if (review != null)
    {
        if (preview || confirmation != null || backup != null)
            throw new InvalidDataException("Unexpected document arguments.");
        var scopes = ReviewedManifest.Load(definition, review);
        using var db = DataStore.OpenDocuments(directory, definition);
        result = action switch
        {
            "index" when enrollWorkspace => DocumentIndex.EnrollWorkspace(db, scopes),
            "index" when enrollProject => DocumentIndex.EnrollProject(db, scopes),
            "index" => DocumentIndex.Refresh(db, scopes, full: full),
            "find" => DocumentIndex.Find(db, scopes, new DocumentQuery(query!)),
            "blocks" => DocumentIndex.ListBlocks(db, scopes, definition.DocumentRoots.Select(s => s.Id).ToArray()),
            "read-block" => DocumentIndex.ReadBlock(db, scopes, scope!, recordId!),
            _ => throw new InvalidDataException("Unknown document operation.")
        };
    }
    else if (preview)
    {
        if (confirmation != null) throw new InvalidDataException("Preview cannot apply a confirmation.");
        result = new { confirmation = InstanceLifecycle.ConfirmationFor(action, directory, definition, backup) };
    }
    else result = InstanceLifecycle.Execute(action, directory, definition, backup, confirmation);
    Console.WriteLine(JsonSerializer.Serialize(new {
        action, installation = definition.Id, kind = definition.Kind, slots = definition.Slots,
        routes = definition.Routes.Length, scopes = review == null ? definition.Scopes.Length : definition.DocumentRoots.Length, result
    }, json));
    return 0;
}
catch (Exception error)
{
    Console.Error.WriteLine(error.Message);
    return 1;
}

internal sealed record Request(string Action, string Directory, InstanceDefinition Definition,
    string? Backup = null, string? Confirmation = null, bool Preview = false,
    string? Review = null, string? Query = null, ArtifactProject? Project = null, JsonElement? Artifact = null,
    string? Scope = null, string? RecordId = null, bool Full = false, bool EnrollWorkspace = false, bool EnrollProject = false);
