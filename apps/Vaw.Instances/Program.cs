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
    var (action, directory, definition, backup, confirmation, preview, review, query, project, artifact) = request;
    if ((action is "index" or "find") != (review != null) || (action == "find") != (query != null))
        throw new InvalidDataException("Document operations require a review. Only find accepts a query.");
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
        result = query == null ? DocumentIndex.Refresh(db, scopes)
            : DocumentIndex.Find(db, scopes, new DocumentQuery(query));
    }
    else if (preview)
    {
        if (confirmation != null) throw new InvalidDataException("Preview cannot apply a confirmation.");
        result = new { confirmation = InstanceLifecycle.ConfirmationFor(action, directory, definition, backup) };
    }
    else result = InstanceLifecycle.Execute(action, directory, definition, backup, confirmation);
    Console.WriteLine(JsonSerializer.Serialize(new {
        action, installation = definition.Id, kind = definition.Kind, slots = definition.Slots,
        routes = definition.Routes.Length, scopes = definition.Scopes.Length, result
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
    string? Review = null, string? Query = null, ArtifactProject? Project = null, JsonElement? Artifact = null);
