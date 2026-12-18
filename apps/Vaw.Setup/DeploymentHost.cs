using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Vaw.Setup;

// The source runtime owns the approval recorder and the pinned GitHub CLI host.
// Never dispatch through a packaged adapter, project script or simulator.
internal sealed class DeploymentHost(VawClient client, Installation scope)
{
    const string Config = ".governance/state/deployment-config/";
    const string Recorder = "operations/approve-deployment.ps1";
    const string Registry = "registry/deployment-host/";
    const string Changed = "The reviewed operation or approval changed. Refresh and review it again.";
    static readonly JsonDocumentOptions Strict = new() { AllowDuplicateProperties = false, MaxDepth = 80 };
    sealed record Grant(string State, string Hash, DateTimeOffset? Expires = null, string? Reference = null);
    sealed record Review(string Verb, string Digest, string Attempt, Grant Grant);
    Review? reviewed;
    int busy;

    public async Task<JsonObject> PrepareAsync(string verb)
    {
        Enter();
        try
        {
            reviewed = null;
            var (preview, ticket) = await ReviewAsync(verb).ConfigureAwait(false);
            reviewed = ticket;
            preview["approvalState"] = ticket.Grant.State;
            preview["approvalExpiresAt"] = ticket.Grant.Expires?.ToString("O");
            return preview;
        }
        finally { Volatile.Write(ref busy, 0); }
    }

    public async Task<JsonObject> ExecuteAsync(string verb, string digest, string approvalReference)
    {
        Enter();
        try
        {
            var ticket = reviewed;
            reviewed = null;
            if (ticket is null || ticket.Verb != verb || ticket.Digest != digest || !IsHash(digest))
                throw new InvalidOperationException(Changed);
            var (preview, current) = await ReviewAsync(verb).ConfigureAwait(false);
            if (current != ticket) throw new InvalidOperationException(Changed);

            // An empty reference means "use this existing grant" only. Never
            // silently replace a revoked, expired, or already redeemed decision.
            var grant = ticket.Grant;
            if (grant.State != "available")
            {
                if (!ValidReference(approvalReference) || approvalReference.StartsWith('-'))
                    throw new InvalidOperationException("An explicit approval reference of 1–160 characters is required.");
                var receipt = await CallAsync(Recorder, ["-Operation", verb, .. Inputs(),
                    "-PlanSha256", digest, "-ApprovalReference", approvalReference]).ConfigureAwait(false);
                grant = ReadGrant(digest, preview["plan"]!);
                if (receipt.Str("status") != "approved" || receipt.Str("planSha256") != digest ||
                    !SamePath(receipt.Str("decision"), Decision(digest)) ||
                    grant.State != "available" || grant.Reference != approvalReference)
                    throw new InvalidDataException("Could not verify the new approval. Inspect it before retrying.");
            }

            if (ReadGrant(digest, preview["plan"]!) != grant) throw new InvalidOperationException(Changed);
            // The worker owns CI waits, interruption recovery and one-shot redemption.
            // Killing a running worker on a UI timeout could leave remote effects.
            var result = await CallAsync("vaw.ps1", ["deployment", verb, .. Inputs(), "-PlanSha256", digest],
                executing: true).ConfigureAwait(false);
            if (result.Str("attempt") != ticket.Attempt || !IsHash(result.Str("digest")) || result.Str("phase").Length == 0)
                throw new InvalidDataException("Unexpected deployment result. Inspect the journal before retrying.");
            return result;
        }
        finally { Volatile.Write(ref busy, 0); }
    }

    void Enter()
    {
        if (Interlocked.Exchange(ref busy, 1) != 0)
            throw new InvalidOperationException("A deployment operation is already in progress.");
    }

    string[] Inputs() => ["-RepositoryPath", scope.Root, "-PolicyPath", Config + "policy.json",
        "-RequestPath", Config + "request.json"];

    async Task<(JsonObject Preview, Review Ticket)> ReviewAsync(string verb)
    {
        if (verb is not ("run" or "resume" or "retry" or "abort" or "rollback" or "supersede") ||
            scope.Type is not ("project" or "workspace") || scope.State != "resolved" || scope.IsMember ||
            scope.Paused || !scope.SkillsEnabled || !Regex.IsMatch(scope.Id, @"\A[a-z0-9][a-z0-9_-]{0,63}\z"))
            throw new InvalidOperationException("Select an active installation owner and an available deployment operation.");
        CheckSource();
        var status = await CallAsync("vaw.ps1", ["deployment", "status", "-RepositoryPath", scope.Root])
            .ConfigureAwait(false);
        if (status.Str("contract") != "deployment/1" || status.Str("hostedExecution") != "github_cli" ||
            status.Str("status") != "local_bound" || status["held"]?.GetValue<bool>() != false ||
            status["localBinding"].Str("state") != "bound" || status["localBinding"].Str("ownerId") != scope.Id ||
            status["localBinding"].Str("mode") != scope.Type ||
            !SamePath(status["agentPrerequisites"].Str("ownerRoot"), scope.Root))
            throw new InvalidOperationException("A released GitHub CLI host bound to this installation owner is required.");
        var preview = await CallAsync("vaw.ps1", ["deployment", "prepare", "-Operation", verb, .. Inputs()])
            .ConfigureAwait(false);
        string digest = preview.Str("planSha256");
        if (preview.Str("status") != "review_required" || preview["canMutate"]?.GetValue<bool>() != false ||
            preview["plan"] is not JsonObject plan || !IsHash(digest) || Digest(plan) != digest ||
            plan.Str("operation") != verb || plan.Str("scope") != scope.Id || !SamePath(plan.Str("root"), scope.Root) ||
            preview["policy"] is not JsonObject policy || preview["request"] is not JsonObject request ||
            policy.Str("contractId") != "deployment/1" || policy.Str("scope") != scope.Id || policy.Str("mode") != scope.Type ||
            request.Str("key") != plan.Str("attempt") || !request.Str("id").StartsWith($"{scope.Id.Length}-{scope.Id}-", StringComparison.Ordinal) ||
            request.Str("policyHash") != plan.Str("policySha256") || Digest(policy) != plan.Str("policySha256") ||
            Digest(request) != plan.Str("requestSha256") || Digest(preview["snapshot"]) != plan.Str("snapshot"))
            throw new InvalidDataException("The host did not return the exact requested plan and snapshot.");

        var binding = Parse(ReadFile(Path.Combine(scope.Root, Config + "github.json"), plan.Str("bindingSha256")));
        // HostedRepository includes a computed fullName in previews, even when
        // the installation only declares the required repository coordinates.
        foreach (var member in binding.Items("members"))
            if (member["repository"] is JsonObject repository && !repository.ContainsKey("fullName"))
                repository["fullName"] = repository.Str("owner") + "/" + repository.Str("name");
        if (binding.Str("contract") != "deployment/github-cli/1" || binding.Str("scope") != scope.Id ||
            plan["accountId"]?.GetValue<long>() is not > 0 || !JsonNode.DeepEquals(binding["accountId"], plan["accountId"]) ||
            preview["destinations"] is not JsonArray { Count: > 0 } ||
            !JsonNode.DeepEquals(binding["members"], preview["destinations"]))
            throw new InvalidDataException("The reviewed GitHub account or destinations differ from the installation binding.");
        return (preview, new(verb, digest, plan.Str("attempt"), ReadGrant(digest, plan)));
    }

    string Decision(string digest) => Path.GetFullPath(Path.Combine(client.Runtime, Registry, "approvals", scope.Id, digest + ".json"));

    Grant ReadGrant(string digest, JsonNode plan)
    {
        string path = Decision(digest);
        if (!RegularPath(path, optional: true)) return new("missing", "");
        var bytes = ReadFile(path);
        var grant = Parse(bytes);
        var issued = grant["issuedAt"]?.GetValue<DateTimeOffset>();
        var expires = grant["expiresAt"]?.GetValue<DateTimeOffset>();
        var now = DateTimeOffset.UtcNow;
        if (!JsonNode.DeepEquals(grant["plan"], plan) || !ValidReference(grant.Str("reference")) ||
            !Guid.TryParseExact(grant.Str("nonce"), "D", out var nonce) || nonce == Guid.Empty ||
            !issued.HasValue || !expires.HasValue || issued > now || expires <= issued || expires - issued > TimeSpan.FromHours(24))
            throw new InvalidDataException("The stored approval is invalid. Inspect it before continuing.");
        string consumed = Path.Combine(client.Runtime, Registry, "consumed", $"{nonce:N}.json");
        string state = RegularPath(consumed, optional: true) ? "consumed" : expires <= now ? "expired" : "available";
        return new(state, Convert.ToHexStringLower(SHA256.HashData(bytes)), expires, grant.Str("reference"));
    }

    void CheckSource()
    {
        var path = client.PowerShell;
        var programs = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var portable = Path.Combine(client.Runtime, "tools", "vaw", "windows-x64");
        var relative = Path.GetRelativePath(portable, path).Split(Path.DirectorySeparatorChar);
        RegularPath(path);
        if (!VawClient.IsVawRoot(client.Runtime) || File.Exists(Path.Combine(client.Runtime, "scripts/runtime/version.json")) ||
            !Path.GetFileName(path).Equals("pwsh.exe", StringComparison.OrdinalIgnoreCase) ||
            !(programs.Length > 0 && path.StartsWith(programs + @"\", StringComparison.OrdinalIgnoreCase) ||
              Vaw.Deployment.InstalledSetupShell.Matches(client.Runtime, path) ||
              relative is [var version, "powershell", "pwsh.exe"] && version.StartsWith("VAW-Setup-", StringComparison.Ordinal)))
            throw new InvalidOperationException("Select the source VAW installation and its trusted PowerShell 7 executable.");
        RegularPath(Path.Combine(client.Runtime, "vaw.ps1"));
        RegularPath(Path.Combine(client.Runtime, "scripts/deployment.ps1"));
        RegularPath(Path.Combine(client.Runtime, "operations/deployment-host.ps1"));
        RegularPath(Path.Combine(client.Runtime, Recorder));
        RegularPath(Path.Combine(client.Runtime, Registry + "current.json"));
        foreach (var file in new[] { "policy.json", "request.json", "github.json", "installation.ps1" })
            RegularPath(Path.Combine(scope.Root, Config + file));
    }

    static bool RegularPath(string path, bool optional = false)
    {
        if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\") || path.StartsWith("//") ||
            path.AsSpan(2).Contains(':') || !SamePath(Path.GetFullPath(path), path.Replace('/', '\\')))
            throw new InvalidDataException("Expected a canonical local deployment path.");
        string current = Path.GetPathRoot(path)!;
        foreach (var part in path[current.Length..].Split(['/', '\\']))
        {
            if (part.Equals(".local", StringComparison.OrdinalIgnoreCase) || part.Trim() != part || part.EndsWith('.'))
                throw new InvalidDataException("Invalid or disposable deployment path.");
            current = Path.Combine(current, part);
            try
            {
                if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0)
                    throw new InvalidDataException("Linked deployment inputs are not supported.");
            }
            catch (FileNotFoundException) when (optional) { return false; }
            catch (DirectoryNotFoundException) when (optional) { return false; }
        }
        if (!File.Exists(path)) throw new InvalidDataException("Missing deployment file: " + Path.GetFileName(path));
        return true;
    }

    static bool SamePath(string left, string right) => left.Equals(right, StringComparison.OrdinalIgnoreCase);
    static bool ValidReference(string value) => !string.IsNullOrWhiteSpace(value) && value.Length <= 160 && !value.Any(char.IsControl);
    static bool IsHash(string value) => Regex.IsMatch(value, @"\A[0-9a-f]{64}\z");
    static string Digest(JsonNode? node) => node is null ? "" :
        Convert.ToHexStringLower(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(node, new JsonSerializerOptions { MaxDepth = 80 })));

    static byte[] ReadFile(string path, string? expected = null)
    {
        RegularPath(path);
        using var stream = File.OpenRead(path);
        if (stream.Length > 32 * 1024 * 1024) throw new InvalidDataException("Deployment input exceeds 32 MiB.");
        var bytes = new byte[stream.Length];
        stream.ReadExactly(bytes);
        if (expected != null && Convert.ToHexStringLower(SHA256.HashData(bytes)) != expected)
            throw new InvalidDataException(Changed);
        return bytes;
    }

    static JsonObject Parse(byte[] bytes) => JsonNode.Parse(bytes, documentOptions: Strict) as JsonObject
        ?? throw new InvalidDataException("Invalid deployment document.");

    async Task<JsonObject> CallAsync(string script, string[] arguments, bool executing = false)
    {
        var response = await VawClient.RunAsync(client.PowerShell,
            ["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                Path.Combine(client.Runtime, script), .. arguments],
            client.Runtime, timeout: executing ? null : TimeSpan.FromMinutes(3),
            prependPath: Path.GetDirectoryName(client.PowerShell)).ConfigureAwait(false);

        // stderr includes progress and may contain private tool diagnostics.
        // Only surface bounded messages from the structured response.
        if (response.ExitCode == 130)
            throw new InvalidOperationException("Observation stopped. Inspect the journal first. Remote work may continue.");
        JsonObject? reply = null;
        try { reply = JsonNode.Parse(response.Output, documentOptions: Strict) as JsonObject; }
        catch (JsonException) { }
        bool terminal = reply.Str("status") is "COMPLETED" or "ROLLED_BACK" or "ABORTED" or "SUPERSEDED";
        if (reply is null || reply.Str("status") is "" or "error" or "interrupted" ||
            response.ExitCode != (executing && !terminal ? 2 : 0) ||
            executing && (reply["terminal"] is not JsonValue flag || !flag.TryGetValue<bool>(out var ended) || ended != terminal))
        {
            string reason = reply.Str("message");
            if (string.IsNullOrWhiteSpace(reason)) reason = $"Deployment host returned an unexpected response (exit {response.ExitCode}).";
            reason = string.Concat(reason.Take(600).Select(c => char.IsControl(c) ? ' ' : c));
            throw new InvalidOperationException(reason + (executing ? " Inspect the journal before retrying." : ""));
        }
        return reply;
    }
}
