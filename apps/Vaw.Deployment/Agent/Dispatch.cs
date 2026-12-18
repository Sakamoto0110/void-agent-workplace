using System.Text.Json;

namespace Vaw.Deployment;

// A local binding identifies installations. Only an independent, expiring
// decision at the source runtime authorizes one reviewed journal transition.
internal sealed record AgentMember(string Id, string ProfileId, string Root);
internal sealed record AgentOwner(string Contract, string RuntimeRoot, string OwnerId, string Mode,
    string Root, AgentMember[] Members);
internal sealed record ReviewedPlan(string Scope, string Root, string Operation, string Attempt,
    long AccountId, string RequestSha256, string PolicySha256, string BindingSha256,
    string InstallationSha256, string ControlsSha256, string JournalDigest, string? Snapshot, bool Recovery);
internal sealed record AgentGrant(ReviewedPlan Plan, string Reference, DateTimeOffset IssuedAt,
    DateTimeOffset ExpiresAt, Guid Nonce);
internal sealed record AgentResult(string Status, string Phase, string Attempt, string Digest,
    string? Snapshot, string? Error, DateTimeOffset? NextCiPollAt, bool Terminal);

internal sealed class Dispatch
{
    readonly Store runtime, registry, files, ownerRoot;
    readonly string owner, governance, policyPath, requestPath;
    readonly Dictionary<string, string> controls = [];
    readonly Policy policy;
    readonly Request request;
    readonly State? previous;
    internal ReviewedPlan Plan { get; }
    string Decision => $"approvals/{owner}/{Wire.Hash(Plan)}.json";
    static readonly StringComparison Paths = OperatingSystem.IsWindows()
        ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;

    internal Dispatch(string root, string scope, string selected, string operation, long account,
        string policyPath, string requestPath)
    {
        Wire.Require(Wire.IsId(scope) && account > 0 &&
            operation is "run" or "resume" or "retry" or "rollback" or "abort" or "supersede",
            "Specify the exact deployment operation and owner.");
        owner = scope;
        runtime = new(root);
        registry = new(runtime.Resolve("registry/deployment-host"));
        Wire.Require(HostedAuthority.Released(runtime.Root), "Deployment owner hold.");
        string local = $"registry/deployment/{owner}.json";
        var record = Wire.Parse<AgentOwner>(Pin(local));
        Wire.Require(record.Contract == "deployment/local/1" && record.OwnerId == owner &&
            record.RuntimeRoot.Equals(runtime.Root, Paths) && record.Mode is "workspace" or "project" &&
            record.Root.Equals(selected, Paths), "Select the locally bound installation owner.");
        ownerRoot = new(record.Root);
        var standalone = record.Mode == "project";
        var project = standalone ? Path.GetFileName(ownerRoot.Root) : null;
        files = new(standalone ? Path.GetDirectoryName(ownerRoot.Root)! : ownerRoot.Root, registry, project);
        governance = (project == null ? "" : project + "/") + ".governance";
        var directory = Json(Pin("registry/activations.json")).GetProperty("activations");
        var maintenance = Json(Pin("installations/maintenance-window.json"));
        Wire.Require(maintenance.GetProperty("admission").GetBoolean() &&
            maintenance.GetProperty("status").GetString() == "completed", "Installation maintenance is active.");
        Pin("registry/deployment-host/current.json");
        foreach (var id in record.Members.Select(x => x.Id).Append(owner).Distinct(StringComparer.Ordinal))
        {
            var entry = directory.GetProperty(id);
            var location = id == owner ? ownerRoot.Root : record.Members.Single(m => m.Id == id).Root;
            var selector = new Store(location).Resolve(".governance/state/activation.json");
            Wire.Require(entry.GetProperty("activationPath").GetString()!.Equals(selector, Paths) &&
                entry.GetProperty("type").GetString() == (id == owner ? record.Mode : "project") &&
                (!entry.TryGetProperty("paused", out var paused) || !paused.GetBoolean()) &&
                (!entry.TryGetProperty("skillsDisabled", out var disabled) || !disabled.GetBoolean()),
                "Changed or paused installation.");
            controls[selector] = Wire.FileHash(selector);
            var profile = new Store(location).Resolve(".governance/profile.json");
            if (File.Exists(profile)) controls[profile] = Wire.FileHash(profile);
        }

        this.policyPath = policyPath;
        this.requestPath = requestPath;
        policy = Canonical<Policy>(policyPath);
        request = Canonical<Request>(requestPath);
        Wire.Require(policy.Scope == owner && policy.Mode == record.Mode &&
            Wire.Same(policy.Membership, record.Members.Select(m => m.Id)) &&
            request.Id.StartsWith($"{owner.Length}-{owner}-", StringComparison.Ordinal),
            "Policy membership or owner prefix mismatch. Use <length>-<owner>-<release> for the request ID.");
        foreach (var target in policy.Members)
        {
            var member = record.Members.Single(m => m.Id == target.Id);
            Wire.Require(files.Resolve(target.Repository).Equals(member.Root, Paths) &&
                Directory.Exists(member.Root), "Repository does not match the registered installation.");
        }
        foreach (var recipe in policy.Recipes)
            Wire.Require(recipe.Path.StartsWith(governance + "/state/deployment-config/", StringComparison.Ordinal),
                "Keep reviewed agent recipes under the owner's deployment-config directory.");
        Admission.Validate(policy, request, files);
        DeploymentWorker.ValidateCliBinding(files, governance, policy, account);
        var binding = GitHubBinding.Load(files, policy, governance);
        Wire.Require(binding.Members.All(m => m.FeedIdentity == null),
            "A package feed requires its own approved provider. GitHub CLI cannot authorize NuGet publication.");
        var journal = new Journal(files, governance, request.Key);
        previous = journal.Latest;
        Wire.Require((operation == "run") == (previous == null) && (previous == null ||
            (Wire.Hash(previous.Request) == Wire.Hash(request) && Wire.Hash(previous.Policy) == request.PolicyHash &&
            (!previous.Terminal || operation == "resume" || operation == "rollback" && previous.Status == "COMPLETED"))),
            "The requested action is not valid for this attempt. Inspect the journal.");
        var snapshot = previous is { Status: "AWAITING_APPROVAL" } && operation == "resume"
            ? previous.Target.Identity : previous?.Approval?.Snapshot;
        string Recipe(string path) => policy.Recipes.SingleOrDefault(x => x.Path == path)?.Sha256
            ?? throw new InvalidDataException("Missing pinned recipe " + path);
        Plan = new(owner, record.Root, operation, request.Key, account, Wire.Hash(request), request.PolicyHash,
            Recipe(DeploymentWorker.CliBindingPath(governance)), Recipe(AgentInstallation.RecipePath(governance)),
            Wire.Hash(controls), journal.Previous, snapshot,
            operation == "rollback" || (operation == "resume" && previous?.Recovering == true));
    }

    static JsonElement Json(byte[] bytes) => JsonSerializer.Deserialize<JsonElement>(bytes, Wire.Format);
    byte[] Pin(string path)
    {
        var name = runtime.Resolve(path);
        var bytes = File.ReadAllBytes(name);
        controls[name] = Wire.Sha(bytes);
        return bytes;
    }

    T Canonical<T>(string path)
    {
        var full = ownerRoot.Resolve(path);
        Wire.Require(new FileInfo(full).Length <= 32 * 1024 * 1024, "Deployment document too large.");
        var bytes = File.ReadAllBytes(full);
        var value = Wire.Parse<T>(bytes);
        Wire.Require(bytes.AsSpan().SequenceEqual(Wire.Bytes(value)), "Use the exact Wire.Bytes document for " + path);
        return value;
    }

    internal object Preview() => new
    {
        status = "review_required", planSha256 = Wire.Hash(Plan), plan = Plan,
        policy, request, destinations = GitHubBinding.Load(files, policy, governance).Members,
        snapshot = Plan.Snapshot == null ? null : previous?.Target,
        preconditions = new {
            priorGeneration = request.ExpectedGeneration,
            priorSelection = request.PreviousSnapshot,
            requiresRecoverableStableRelease = true, bootstrapSupported = false,
            requiresProtectedBase = true, remoteState = "checked_by_authorized_worker"
        },
        journalStatus = previous?.Status, canMutate = false
    };

    void CheckInputs()
    {
        Wire.Require(HostedAuthority.Released(runtime.Root), "Deployment owner hold.");
        foreach (var (path, digest) in controls)
        {
            var actual = new Store(Path.GetDirectoryName(path)!).Resolve(Path.GetFileName(path));
            Wire.Require(Wire.FileHash(actual) == digest, "Deployment registration or approval controls changed.");
        }
        Wire.Require(Wire.FileHash(ownerRoot.Resolve(policyPath)) == Plan.PolicySha256 &&
            Wire.FileHash(ownerRoot.Resolve(requestPath)) == Plan.RequestSha256,
            "Policy or request changed after preview.");
        Admission.Validate(policy, request, files);
    }

    internal AgentGrant CheckGrant(string digest, AgentGrant? active = null)
    {
        Wire.Require(digest == Wire.Hash(Plan) && registry.Exists(Decision),
            "Missing or stale owner approval. Prepare and review the exact operation.");
        var grant = registry.Read<AgentGrant>(Decision);
        var now = DateTimeOffset.UtcNow;
        Wire.Require(grant.Plan == Plan && (active == null || active == grant) && grant.IssuedAt <= now &&
            grant.ExpiresAt > now && grant.ExpiresAt <= grant.IssuedAt.AddHours(24) &&
            !string.IsNullOrWhiteSpace(grant.Reference) && grant.Reference.Length <= 160 &&
            !grant.Reference.Any(char.IsControl) && grant.Nonce != Guid.Empty,
            "Expired, changed or revoked deployment approval.");
        CheckInputs();
        return grant;
    }

    internal async Task<AgentResult> Execute(string digest, string shell, CancellationToken stop)
    {
        var grant = CheckGrant(digest);
        var authority = new HostedDeploymentApproval(runtime.Root, owner, Plan.RequestSha256, Plan.BindingSha256);
        void Recheck(string _) { stop.ThrowIfCancellationRequested(); CheckGrant(digest, grant); }
        Approval? Publish(Snapshot snapshot)
        {
            Recheck("publish");
            if (Plan.Snapshot == null || Plan.Snapshot != snapshot.Identity) return null;
            return previous?.Approval ?? new(owner, request.Key, snapshot.Identity, request.PolicyHash, grant.Reference);
        }
        var installation = new AgentInstallation(files, policy, request, authority, Recheck, Publish,
            Plan.InstallationSha256, governance, shell, stop)
        {
            Decision = new(grant.Nonce.ToString("N"), digest, Wire.Hash(grant))
        };
        stop.ThrowIfCancellationRequested();
        installation.Guard(policy, request, Plan.Operation);
        // Create-only redemption prevents a second process from using a grant,
        // including when an interrupted attempt produced no journal event.
        string consumed = $"consumed/{grant.Nonce:N}.json";
        try { registry.Put(consumed, grant); }
        catch (IOException) when (registry.Exists(consumed))
        {
            throw new InvalidDataException("This approval has been used. Inspect the journal and review the next operation.");
        }
        using var worker = DeploymentWorker.OpenAuthorizedCli(files, governance, policy, request, installation,
            Plan.BindingSha256);
        var state = await worker.RunAsync(Plan.Operation, Plan.JournalDigest, stop, new Reporter());
        return new(state.Status, state.Phase, request.Key, worker.Inspect().Digest,
            state.Integrated.Count == policy.Members.Length ? state.Target.Identity : null,
            state.Error, state.NextCiPollAt, state.Terminal);
    }

    sealed class Reporter : IProgress<State>
    {
        public void Report(State value) =>
            Console.Error.WriteLine($"VAW {value.Request.Key} {value.Phase} {value.Status} {value.NextCiPollAt:O}");
    }
}
