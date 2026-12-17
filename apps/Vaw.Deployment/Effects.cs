namespace Vaw.Deployment;

public interface IRepository
{
    string ResolveSource(string branch);
    GitPlan Prepare(string baseBranch, string topicBranch, string sourceSha, string strategy, string operationId);
    string Push(GitPlan plan);
    GitObservation Observe(GitPlan plan);
    string Integrate(GitPlan plan);
    string Rollback(GitPlan plan);
    bool VerifyRecovered(GitPlan plan);
}

public sealed class LocalRepository(GitDelivery git) : IRepository
{
    public string ResolveSource(string branch) => git.ResolveSource(branch);
    public GitPlan Prepare(string baseBranch, string topicBranch, string sourceSha, string strategy, string operationId)
        => git.Prepare(baseBranch, topicBranch, sourceSha, strategy, operationId);
    public string Push(GitPlan p) => git.Push(p);
    public GitObservation Observe(GitPlan p) => git.Observe(p);
    public string Integrate(GitPlan p) => git.Integrate(p);
    public string Rollback(GitPlan p) => git.Rollback(p);
    public bool VerifyRecovered(GitPlan p) => git.VerifyRecovered(p);
}

// The installation supplies its own authority. Request data never selects a provider or executable.
// Implementations must probe the destination first, bind requests to the attempt and tolerate lost replies.
public interface IDeploymentInstallation
{
    void Guard(Policy policy, Request request, string action);
    Package Build(Target member, GitPlan plan, bool integrated, IReadOnlyDictionary<string, Package> dependencies);
    void CheckRecoverable(Selection previous);
    Approval? GetApproval(Snapshot snapshot);
    Selection Selected();
    void Select(long expectedGeneration, Snapshot snapshot);
    void SetBarrier(bool closed);
    bool BarrierClosed();
    void Adopt(Consumer consumer, Selection target);
    bool Using(Consumer consumer, Selection target);
    void VerifyActivation(Selection selection);
}

public interface IEffects : IDeploymentInstallation
{
    IRepository Git(Target member);
    Pull EnsurePull(Target member, GitPlan plan);
    Pull? InspectPull(Target member, GitPlan plan);
    // Honor the per-query cancellation token. Report transient connectivity or rate limits
    // with RetryLater, and return only provider-confirmed check identities and states.
    CheckRun[] Checks(Target member, GitPlan plan, int retry, bool integrated, CancellationToken cancellationToken,
        Pull? pull = null, CheckRun[]? previous = null);
    Release? CurrentRelease(Target member);
    Release? FindRelease(Target member, string version);
    void Publish(Target member, Package package);
    void RestoreRelease(Target member, Package package, Release? previous);
}

public sealed class Waiting(string state, string reason) : Exception(reason)
{
    public string Status => state;
}

// Keep transport faults distinct from proof of an unsuccessful operation.
public sealed class Uncertain(string reason) : Exception(reason);
public sealed class RetryLater(string reason) : Exception(reason);
