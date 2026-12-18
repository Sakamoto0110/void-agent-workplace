using System.IO;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Vaw.Setup;

internal sealed class DeploymentReport
{
    internal sealed record Attempt(string Key, string Label);
    internal Attempt[] Attempts { get; }
    public JsonObject View { get; }
    public JsonObject? State { get; }
    public string Key => View.Str("key");
    public string Digest => View.Str("digest");
    public bool Held => View["held"] is not JsonValue x || !x.TryGetValue<bool>(out var held) || held;
    public bool CanMutate => !Held && View.Flag("canMutate") && View.Str("hostedExecution") == "simulated";
    public string Label => State?.Str("status").Replace('_', ' ') ?? "No attempts";
    public string Reason => View.Str("reason") is { Length: > 0 } message ? message :
        Held ? "Owner hold. Inspection is available while deployment is blocked." :
        !CanMutate ? "Owner hold released. Deployment requires installation authority." :
        "Select a section to inspect the recorded state. Each action requires a separate review.";
    internal static string Value(JsonNode? node, string key, string fallback = "—") =>
        node is JsonObject && node[key] is JsonValue v && v.ToString() is { Length: > 0 } s ? s : fallback;
    internal static string LocalTime(string stamp) => DateTimeOffset.TryParse(stamp, out var instant)
        ? instant.ToLocalTime().ToString("g") : stamp;

    public DeploymentReport(JsonObject view, string scope, string? requestedKey)
    {
        View = view;
        State = view["state"]?.AsObject();
        if (View.Str("status") != "deployment-view" || View.Str("scope") != scope || View["attempts"] is not JsonArray)
            throw new InvalidDataException("The response does not belong to the selected scope.");
        Attempts = view.Items("attempts").Select(a => new Attempt(a.Str("key"),
            $"{a.Str("key")}     {Value(a, "status").Replace('_', ' ')}     {LocalTime(Value(a, "at", ""))}")).ToArray();
        if (Attempts.Any(a => a.Key.Length == 0) || Attempts.Select(a => a.Key).Distinct().Count() != Attempts.Length ||
            (!string.IsNullOrEmpty(requestedKey) && Key != requestedKey))
            throw new InvalidDataException("The deployment attempt changed. Refresh the scope.");
        if (State == null && Attempts.Length == 0 && Key.Length == 0) return;
        if (State == null || !Attempts.Any(a => a.Key == Key) ||
            State["policy"].Str("scope") != scope || State["request"] is not JsonObject input ||
            Key != $"{input.Str("id")}-{Value(input, "attempt")}" || State.Str("status").Length == 0)
            throw new InvalidDataException("The selected journal and its deployment identity disagree.");
    }

    public string? Blocked(string verb)
    {
        if (State is null || !CanMutate) return Reason;
        if (!View.Flag("verified") || !Regex.IsMatch(Digest, @"\A[0-9a-fA-F]{64}\z"))
            return "The journal revision needs verification.";
        if (verb is not ("retry" or "resume" or "abort" or "rollback")) return "Unknown operation.";
        var command = View["actions"]?[verb];
        if (!command.Flag("enabled")) return command.Str("reason") is { Length: > 0 } why ? why : "Policy blocks this operation.";
        if (verb == "rollback" && !View.Items("preview").Any())
            return "A recovery preview is required before rollback.";
        return null;
    }

    internal string Summary(string scope, string verb)
    {
        var message = new StringBuilder();
        message.AppendLine($"Scope   {scope}").AppendLine($"Attempt   {Key}").AppendLine($"State   {Label}")
            .AppendLine($"Revision   {Digest}").AppendLine();
        if (verb == "rollback")
        {
            message.AppendLine("Review each proposed recovery effect.").AppendLine();
            foreach (var step in View.Items("preview"))
                message.AppendLine($"{step.Str("project")}   {step.Str("action")}")
                       .AppendLine($"{Value(step, "from")}  →  {Value(step, "to")}").AppendLine();
        }
        else message.AppendLine(verb switch
        {
            "retry" => "Retry eligible CI checks for the selected attempt using the same inputs.",
            "resume" => "Reconcile the attempt and resume authorized steps.",
            "abort" => "Stop this attempt if the coordinator verifies it can be safely abandoned.",
            _ => "Unexpected action."
        });
        return message.ToString();
    }
}
