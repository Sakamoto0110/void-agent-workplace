namespace Vaw.Deployment;

// The installation, not a request, supplies the recipe digest, publication
// decision and operation guard. The coordinator journals effects and probes
// the destination on resumption. Never substitute the journal for a live probe.
public sealed partial class AgentInstallation : IHostedDeploymentInstallation
{
    readonly Store files;
    readonly Policy policy;
    readonly Request request;
    readonly HostedDeploymentApproval approval;
    readonly Action<string> revalidate;
    readonly Func<Snapshot, Approval?> publicationApproval;
    readonly string installationSha256, governance, shell;
    readonly CancellationToken stop;
    string? operation;
    // A receipt identifies the consumed decision, never a credential or a new
    // grant. Only the dispatcher can bind it to a real installation process.
    internal sealed record Redemption(string Nonce, string PlanSha256, string ReceiptSha256);
    internal Redemption? Decision { get; init; }

    public static string RecipePath(string governance) => governance + "/state/deployment-config/installation.ps1";
    string Assets => governance + "/state/deployment-assets";

    public AgentInstallation(Store files, Policy policy, Request request, HostedDeploymentApproval approval,
        Action<string> revalidate, Func<Snapshot, Approval?> publicationApproval, string installationSha256,
        string governance, string powerShell, CancellationToken stop = default)
    {
        this.files = files;
        this.policy = Wire.Parse<Policy>(Wire.Bytes(policy));
        this.request = Wire.Parse<Request>(Wire.Bytes(request));
        this.approval = approval;
        this.revalidate = revalidate;
        this.publicationApproval = publicationApproval;
        this.installationSha256 = installationSha256;
        this.governance = governance;
        this.stop = stop;
        Admission.Validate(this.policy, this.request, files);
        Wire.Require(approval.Scope == policy.Scope && approval.RequestSha256 == Wire.Hash(request) &&
            Wire.Digest(approval.BindingSha256) && Wire.Digest(installationSha256) &&
            policy.Recipes.Any(r => r.Path == RecipePath(governance) && r.Sha256 == installationSha256) &&
            governance == (policy.Mode == "project" ? policy.Members.Single().Repository + "/" : "") + ".governance",
            "Missing or mismatched installation recipe approval.");
        shell = TrustedShell(powerShell, approval.RuntimeRoot);
    }

    public HostedDeploymentApproval? DeploymentApproval =>
        HostedAuthority.Released(approval.RuntimeRoot) ? approval : null;

    public void Guard(Policy current, Request candidate, string action)
    {
        operation = null;
        stop.ThrowIfCancellationRequested();
        if (string.IsNullOrWhiteSpace(action) || Wire.Hash(current) != request.PolicyHash ||
            Wire.Hash(candidate) != approval.RequestSha256 || DeploymentApproval == null)
            throw new UnauthorizedAccessException("Operation requires the admitted request and owner release.");
        revalidate(action);
        operation = action;
    }

    void Recheck()
    {
        stop.ThrowIfCancellationRequested();
        if (operation == null || DeploymentApproval == null)
            throw new UnauthorizedAccessException("No active installation operation.");
        revalidate(operation);
        Admission.Validate(policy, request, files);
    }

    void RequireEffect(string name)
    {
        Recheck();
        if (operation != name) throw new UnauthorizedAccessException("Unexpected installation effect.");
    }

    static void Confine(FilePin pin, string directory) =>
        Wire.Require(pin.Path.StartsWith(directory + "/", StringComparison.Ordinal),
            "Installation evidence is outside its approved asset directory.");

    void VerifyProduct(Target member, Package package, string commit, string tree, string version,
        IReadOnlyDictionary<string, Package> dependencies, string directory)
    {
        foreach (var build in package.Builds)
        {
            Confine(build.Evidence, directory);
            foreach (var asset in build.Artifacts) Confine(asset, directory);
            Wire.Require(member.DependsOn.Length == 0 || build.Resolved != null,
                "Missing observations of effective dependency inputs.");
            if (build.Resolved != null)
                foreach (var use in build.Resolved.Values)
                {
                    Confine(use.Evidence, directory);
                    foreach (var input in use.Inputs) Confine(input, Assets);
                }
        }
        Admission.Qualify(member, package, commit, tree, version, dependencies, files);
    }

    public Package Build(Target member, GitPlan plan, bool integrated, IReadOnlyDictionary<string, Package> dependencies)
    {
        string phase = integrated ? "integrated" : "candidate";
        RequireEffect("qualify-" + phase + "/" + member.Id);
        var source = request.Sources.Single(s => s.Id == member.Id);
        Wire.Require(Wire.Hash(member) == Wire.Hash(policy.Members.Single(m => m.Id == member.Id)) &&
            plan.SourceSha == source.Head && plan.BaseSha == source.Base &&
            plan.BaseBranch == member.BaseBranch && plan.TopicBranch == source.Topic &&
            plan.Strategy == member.MergeMethod && Wire.Commit(plan.TreeSha) && Wire.Commit(plan.IntegratedSha),
            "Unexpected installation build target.");
        var inputs = member.DependsOn.ToDictionary(id => id, id => dependencies[id]);
        var commit = integrated ? plan.IntegratedSha : plan.SourceSha;
        var output = $"{Assets}/{request.Key}/{phase}/{member.Id}";
        files.Resolve(output);
        var result = Invoke<Package>("build", new { member, source, plan, commit, phase, inputs, output });
        VerifyProduct(member, result, commit, plan.TreeSha, source.Version, inputs, output);
        return result;
    }

    void CheckScope(Snapshot snapshot)
    {
        Wire.Require(snapshot.Scope == policy.Scope && Wire.Digest(snapshot.Policy) &&
            Wire.Same(snapshot.Packages.Keys, policy.Membership) &&
            snapshot.Packages.All(kv => kv.Key == kv.Value.Id), "Unexpected installation snapshot.");
    }

    public void CheckRecoverable(Selection previous)
    {
        Recheck();
        CheckScope(previous.Snapshot);
        Wire.Require(previous.Snapshot.Identity == request.PreviousSnapshot &&
            previous.Generation == request.ExpectedGeneration, "Unexpected recovery selection.");
        var prior = previous.Snapshot.Packages;
        foreach (var m in Admission.Order(policy))
        {
            var p = prior[m.Id];
            VerifyProduct(m, p, p.Commit, p.Tree, p.Version, prior, Assets);
        }
        Wire.Require(Invoke<bool>("recoverable", new { previous, identity = previous.Snapshot.Identity }),
            "The previous selection is not recoverable.");
    }

    public Approval? GetApproval(Snapshot snapshot)
    {
        Recheck();
        CheckScope(snapshot);
        Wire.Require(snapshot.Policy == request.PolicyHash, "Approval policy changed.");
        var decision = publicationApproval(Wire.Parse<Snapshot>(Wire.Bytes(snapshot)));
        if (decision != null)
            Wire.Require(decision.Attempt == request.Key && decision.Policy == request.PolicyHash &&
                decision.Scope == policy.Scope && decision.Snapshot == snapshot.Identity &&
                !string.IsNullOrWhiteSpace(decision.Authority), "Installation approval mismatch.");
        return decision;
    }

    public Selection Selected()
    {
        var selection = Invoke<Selection>("selected", new { });
        CheckScope(selection.Snapshot);
        Wire.Require(selection.Generation > 0, "Invalid installation generation.");
        return selection;
    }

    public void Select(long expectedGeneration, Snapshot snapshot)
    {
        bool restoring = snapshot.Identity == request.PreviousSnapshot;
        RequireEffect(restoring ? "recover/select" : "promote/select");
        CheckScope(snapshot);
        var current = Selected();
        Wire.Require(BarrierClosed() && current.Generation == expectedGeneration &&
            expectedGeneration == checked(request.ExpectedGeneration + (restoring ? 1 : 0)) &&
            (restoring ? current.Snapshot.Policy == request.PolicyHash :
                current.Snapshot.Identity == request.PreviousSnapshot && GetApproval(snapshot) != null),
            "Activation precondition changed.");
        var selection = new Selection(checked(expectedGeneration + 1), snapshot);
        var identity = snapshot.Identity;
        Wire.Require(Invoke<bool>("select", Decision is null ? new { current, selection, identity } :
            new { current, selection, identity, decision = Decision }),
            "Installation refused selection.");
    }

    public bool BarrierClosed() => Invoke<bool>("barrier", new { });

    public void SetBarrier(bool closed)
    {
        var phase = operation?.StartsWith("recover/", StringComparison.Ordinal) == true ? "recover" : "promote";
        RequireEffect(phase + (closed ? "/close" : "/open"));
        Wire.Require(Invoke<bool>("set-barrier", Decision is null ? new { closed } :
            new { closed, decision = Decision }), "Installation refused barrier change.");
    }

    void CheckConsumer(Consumer consumer, Selection selection)
    {
        CheckScope(selection.Snapshot);
        Wire.Require(policy.Consumers.Any(c => Wire.Hash(c) == Wire.Hash(consumer)),
            "Unregistered consumer.");
    }

    public void Adopt(Consumer consumer, Selection target)
    {
        CheckConsumer(consumer, target);
        var restoring = target.Snapshot.Identity == request.PreviousSnapshot;
        RequireEffect((restoring ? "recover" : "promote") + "/adopt/" + consumer.Id);
        Wire.Require(BarrierClosed() && Wire.Hash(Selected()) == Wire.Hash(target),
            "Adoption requires a closed barrier and current selection.");
        Wire.Require(Invoke<bool>("adopt", Decision is null ? new { consumer, target } :
            new { consumer, target, decision = Decision }), "Installation refused adoption.");
    }

    // A consumer reports the hashes of the actual loaded or resolved files.
    // Do not pass expected hashes to this probe or accept a success flag.
    sealed record Observation(long Generation, Dictionary<string, Dictionary<string,string>> Products);

    public bool Using(Consumer consumer, Selection target)
    {
        CheckConsumer(consumer, target);
        var observed = Invoke<Observation>("observe", new { consumer });
        if (observed.Generation != target.Generation || !Wire.Same(consumer.Products, observed.Products.Keys))
            return false;
        foreach (var id in consumer.Products)
        {
            var filesInUse = observed.Products[id];
            var assets = target.Snapshot.Packages[id].Builds.SelectMany(b => b.Artifacts).ToArray();
            if (filesInUse.Count != assets.Length ||
                assets.Any(pin => filesInUse.GetValueOrDefault(Path.GetFileName(pin.Path)) != pin.Sha256))
                return false;
        }
        return true;
    }

    public void VerifyActivation(Selection selection)
    {
        Wire.Require(Wire.Hash(Selected()) == Wire.Hash(selection) &&
            policy.Consumers.All(c => Using(c, selection)) &&
            Invoke<bool>("verify", new { selection, identity = selection.Snapshot.Identity }),
            "Active consumer evidence differs from the selection.");
    }
}
