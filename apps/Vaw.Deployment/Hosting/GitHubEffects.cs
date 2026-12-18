namespace Vaw.Deployment;

// Installation services own the baseline, the build environment and approval.
// They cannot replace the hosted provider or grant authority from a policy field.
internal sealed class GitHubEffects : IEffects, IStagedDelivery, IPhaseChecks
{
    readonly Policy policy;
    readonly GitHubBinding binding;
    readonly IDeploymentInstallation installation;
    readonly string requestHash;
    readonly GitHubTransport? transport;
    readonly Dictionary<string, IHostedRepository> repositories = [];
    readonly Dictionary<string, IGitHubReleases> releases = [];
    readonly Dictionary<string, GitHubActions> actions = [];

    internal GitHubEffects(Store files, Policy policy, Request request, Selection previous,
        IDeploymentInstallation installation, GitHubBinding binding, IGitHubApi api,
        Func<HostedMember, Target, IHostedRepository> git,
        Func<HostedMember, Target, Package, IGitHubReleases> publisher, string? cliGovernance = null)
    {
        this.policy = policy;
        this.binding = binding;
        this.installation = installation;
        transport = api as GitHubTransport;
        requestHash = Wire.Hash(request);
        Admission.Validate(policy, request, files);
        Wire.Require(Wire.Hash(GitHubBinding.Load(files, policy, cliGovernance)) == Wire.Hash(binding) &&
            previous.Snapshot.Identity == request.PreviousSnapshot && previous.Generation == request.ExpectedGeneration &&
            Wire.Same(previous.Snapshot.Packages.Keys, policy.Membership), "Hosted deployment binding changed.");
        foreach (var target in policy.Members)
        {
            var member = binding.Members.Single(b => b.Member == target.Id);
            var source = request.Sources.Single(s => s.Id == target.Id);
            Wire.Require(source.Head != source.Base || member.Workflows.All(w =>
                w.CandidateEvent == "workflow_dispatch" && w.IntegratedEvent == "workflow_dispatch"),
                "Unchanged members require fresh dispatches for both CI gates.");
            repositories.Add(target.Id, git(member, target));
            releases.Add(target.Id, publisher(member, target, previous.Snapshot.Packages[target.Id]));
            actions.Add(target.Id, new GitHubActions(api, member, binding.ActorId, files, request));
        }
    }

    public void Guard(Policy policy, Request request, string action)
    {
        Wire.Require(Wire.Hash(request) == requestHash && request.PolicyHash == Wire.Hash(policy), "Attempt changed.");
        if (transport != null) transport.Guard(policy, request, action);
        else installation.Guard(policy, request, action);
    }

    public IRepository Git(Target member) => repositories[member.Id];
    public bool Deferred(Target member, CheckPolicy check, CheckRun[] observed)
        => new HandoffContext(policy, binding, new Dictionary<string, CheckRun[]>())
            .Deferred(member, check.Workflow, observed);
    public Pull EnsurePull(Target member, GitPlan plan) => repositories[member.Id].EnsurePull(plan);
    public Pull? InspectPull(Target member, GitPlan plan) => repositories[member.Id].InspectPull(plan);

    public CheckRun[] Checks(Target member, GitPlan plan, int retry, bool integrated, CancellationToken cancellationToken,
        Pull? pull = null, CheckRun[]? previous = null)
        => actions[member.Id].Observe(member, plan, integrated, pull, retry, previous, cancellationToken);

    public CheckRun[] ChecksWithDependencies(Target member, GitPlan plan, int retry, bool integrated,
        CancellationToken cancellationToken, Pull? pull, CheckRun[]? previous,
        IReadOnlyDictionary<string, CheckRun[]> completed, Dictionary<string, PendingWorkflow> pending)
        => actions[member.Id].Observe(member, plan, integrated, pull, retry, previous, cancellationToken,
            new(policy, binding, completed), pending);

    public Package Build(Target member, GitPlan plan, bool integrated, IReadOnlyDictionary<string, Package> dependencies)
    {
        var product = installation.Build(member, plan, integrated, dependencies);
        Wire.Require(member.DependsOn.Length == 0 || product.Builds.All(b => b.Resolved != null),
            "Hosted build lacks effective dependency evidence for " + member.Id);
        return product;
    }

    public Release? CurrentRelease(Target member) => releases[member.Id].CurrentRelease(member);
    public Release? FindRelease(Target member, string version) => releases[member.Id].FindRelease(member, version);
    public Release Prepare(Target member, Package package) => releases[member.Id].Prepare(member, package);
    public Release VerifyPrepared(Target member, Package package) => releases[member.Id].VerifyPrepared(member, package);
    public void Publish(Target member, Package package) => releases[member.Id].Publish(member, package);
    public void RestoreRelease(Target member, Package package, Release? previous)
        => releases[member.Id].RestoreRelease(member, package, previous);
    public void VerifyRecovered(Target member, Package package, Release? previous, bool ticketRequired)
        => releases[member.Id].VerifyRecovered(member, package, previous, ticketRequired);

    public void CheckRecoverable(Selection previous) => installation.CheckRecoverable(previous);
    public Approval? GetApproval(Snapshot snapshot) => installation.GetApproval(snapshot);
    public Selection Selected() => installation.Selected();
    public void Select(long expectedGeneration, Snapshot snapshot)
    {
        transport?.Recheck();
        installation.Select(expectedGeneration, snapshot);
    }
    public void SetBarrier(bool closed)
    {
        transport?.Recheck();
        installation.SetBarrier(closed);
    }
    public bool BarrierClosed() => installation.BarrierClosed();
    public void Adopt(Consumer consumer, Selection target)
    {
        transport?.Recheck();
        installation.Adopt(consumer, target);
    }
    public bool Using(Consumer consumer, Selection target) => installation.Using(consumer, target);
    public void VerifyActivation(Selection selection) => installation.VerifyActivation(selection);
}
