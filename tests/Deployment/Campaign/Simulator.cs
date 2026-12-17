using Vaw.Deployment;
using System.Text;
using System.Diagnostics;

namespace Campaign;

// Separate destination files are the provider's own view. The controller never reads
// the injection request or verifier's expected outcome. Synthetic builds model the
// fast fault matrix. The full rehearsal replaces these with actual package receipts.
public sealed class Simulator(Store store, Policy policy, Request request, string fault, Action<string> point,
    Dictionary<string,IRepository>? repositories = null, IQualification? qualification = null) : IEffects
{
    const string Active = "baseline/current.json";
    const string Closed = "baseline/blocked.json";
    public static string Product(Target member) => $"registry/{member.Package}";
    string Pr(Target m) => $"host/{m.Id}/{request.Key}.pr.json";
    public static string Receipt(string name) => $"actions/{name}.json";
    public static void Once<T>(Store files, string path, T value)
    {
        if (!files.Exists(path)) files.Put(path, value);
        else Wire.Require(Wire.Hash(files.Read<T>(path)) == Wire.Hash(value), "Conflicting provider operation " + path);
    }
    public void Guard(Policy p, Request req, string action)
    {
        if (fault == "C08") throw new UnauthorizedAccessException("Test credential expired.");
        if (fault == "C09" && action.StartsWith("merge/")) throw new UnauthorizedAccessException("Integration rights withdrawn.");
        if (fault == "F06" && action.StartsWith("recover/")) throw new UnauthorizedAccessException("Recovery rights withdrawn.");
        var current = store.Read<Policy>("policy.json");
        Wire.Require(Wire.Hash(current) == Wire.Hash(p) && p.Scope == policy.Scope &&
            req.PolicyHash == Wire.Hash(current) && Wire.Hash(request) == Wire.Hash(req), "Authority changed.");
        if (action.Contains("delete", StringComparison.OrdinalIgnoreCase))
            throw new UnauthorizedAccessException("No deletion authority.");
    }

    readonly Dictionary<string,IRepository> instances = [];
    public IRepository Git(Target m)
    {
        if (repositories != null) return repositories[m.Id];
        if (!instances.TryGetValue(m.Id, out var git))
            instances[m.Id] = git = new SyntheticGit(store, m, point);
        return git;
    }

    public Package Build(Target m, GitPlan plan, bool integrated, IReadOnlyDictionary<string,Package> dependencies)
    {
        if (qualification != null) return qualification.Build(m, plan, integrated, dependencies);
        var phase = integrated ? "integrated" : "candidate";
        if (fault == "B01" && m.Id == "lib" || fault == "B02" && m.Id == "engine")
            throw new InvalidOperationException("Compiler failed for " + m.Id);
        var commit = integrated ? plan.IntegratedSha : plan.SourceSha;
        var inputs = m.DependsOn.ToDictionary(d => d, d => dependencies[d].Digest);
        if (fault == "A05" && m.Id == "inspector") inputs.Add("hidden", Wire.Hash("hidden"));
        if (fault == "D05" && m.Id == "editor") inputs["inspector"] = Selected().Snapshot.Packages["inspector"].Digest;
        if (fault == "D10" && m.Id == "inspector") inputs["lib"] = Wire.Hash("another candidate");
        var tests = m.Tests;
        if (fault == "B03" && m.Id == "inspector" || fault == "B04" && m.Id == "editor") tests = [];
        var tree = fault == "B10" && integrated ? Wire.Hash("unexpected tree") : plan.TreeSha;
        var version = request.Sources.Single(s => s.Id == m.Id).Version;
        return Fixture.Pack(store, m, commit, tree, version, inputs, tests, $"{request.Key}/{phase}");
    }

    public Pull EnsurePull(Target member, GitPlan plan)
    {
        var pr = new Pull(Wire.Hash(plan.OperationId)[..12], plan.SourceSha, plan.BaseSha, "ready");
        Once(store, Pr(member), pr);
        point("pr-opened/" + member.Id);
        return pr;
    }

    public Pull? InspectPull(Target member, GitPlan plan)
    {
        var pr = store.Read<Pull>(Pr(member));
        if (fault == "C10") return pr with { Base = Wire.Hash("other") };
        return pr;
    }

    public Func<Target, bool, CheckRun[], CheckRun[]>? CheckResponse { get; init; }

    public CheckRun[] Checks(Target m, GitPlan plan, int retry, bool integrated, CancellationToken cancellationToken,
        Pull? pull = null, CheckRun[]? previous = null)
    {
        cancellationToken.ThrowIfCancellationRequested();
        if (fault == "C07") throw new RetryLater("Rate limited.");
        string head = integrated ? plan.IntegratedSha : plan.SourceSha;
        var phase = integrated ? "post" : "pre";
        var result = "success";
        if (m.Id == "inspector")
        {
            if (integrated && store.Exists("host/revoked.json"))
                return [new("build","lab-ci","qualify","revoked",1,head,plan.BaseSha,"failed","host/revoked.json")];
            if (fault == "B05") result = "running";
            if (fault == "B06" && retry == 0) result = "failed";
            if (fault == "B07") head = plan.BaseSha;
            if (fault == "B08") return [];
            if (fault == "B09") result = "cancelled";
        }
        var checks = m.Checks.Select(check =>
        {
            var run = Wire.Hash(new { request.Key, m.Id, phase, plan.SourceSha, check.Workflow });
            var path = $"host/{m.Id}/runs/{run}-{retry + 1}.json";
            var row = new CheckRun(check.Name, check.Publisher, check.Workflow, run, retry + 1, head, plan.BaseSha, result, path);
            if (store.Exists(path) && store.Read<CheckRun>(path) is { State: "running" or "pending" } started &&
                started with {State = row.State} == row)
                store.Put(path, row, true);
            else Once(store, path, row);
            return store.Read<CheckRun>(path);
        }).ToArray();
        return CheckResponse?.Invoke(m, integrated, checks) ?? checks;
    }

    public Release? CurrentRelease(Target m) => store.Read<Release>(Product(m) + "/current.json");
    public Release? FindRelease(Target m, string version)
    {
        string versionPath = $"{Product(m)}/{version}/release.json";
        if (!store.Exists(versionPath)) return null;
        var release = store.Read<Release>(versionPath);
        foreach (var (asset, sha) in release.Assets)
            Wire.Require(Wire.FileHash(store.Resolve($"{Product(m)}/{version}/{asset}")) == sha, "Registry digest mismatch.");
        return release;
    }

    public void Publish(Target m, Package package)
    {
        if (fault == "D03" && m.Id == "inspector" || fault == "D04" && m.Id == "editor")
            throw new InvalidOperationException("Publication refused for " + m.Id);
        var previous = CurrentRelease(m)!;
        var desired = Fixture.ReleaseFor(m, package);
        Wire.Require(Wire.Hash(previous) == Wire.Hash(store.Read<Release>($"registry/{m.Package}/prior.json")) ||
            Wire.Hash(previous) == Wire.Hash(desired), "External publication conflict.");
        Fixture.Upload(store, m, package, point);
        if (fault == "C05") throw new RetryLater("Lost release response.");
    }

    public void RestoreRelease(Target m, Package package, Release? prior)
    {
        if (fault == "F10") throw new Uncertain("Registry offline.");
        var current = CurrentRelease(m)!;
        var version = $"{Product(m)}/{package.Version}";
        var expected = Fixture.ReleaseFor(m, package);
        if (store.Exists(version + "/release.json"))
        {
            var observation = FindRelease(m, package.Version)!;
            Wire.Require(Wire.Hash(observation with { Visibility = "published" }) == Wire.Hash(expected),
                "Foreign release cannot be withdrawn.");
            store.Put(version + "/release.json", observation with { Visibility = "withdrawn" }, true);
        }
        if (store.Exists(version + "/staged.json"))
        {
            Wire.Require(store.Read<string>(version + "/staged.json") == package.Digest, "Unowned staging area.");
            Once(store, version + "/withdrawn.json", package.Digest);
        }
        if (Wire.Hash(current) == Wire.Hash(prior)) return;
        Wire.Require(Wire.Hash(current) == Wire.Hash(expected), "Current version changed.");
        store.Put(Product(m) + "/current.json", prior, true);
    }

    public void CheckRecoverable(Selection previous)
    {
        if (fault == "F08") throw new InvalidDataException("Approval revoked.");
        Wire.Require(store.Read<string>("baseline/prior-approval.json") == previous.Snapshot.Identity, "Prior approval missing.");
        foreach (var m in Admission.Order(policy))
        {
            var package = previous.Snapshot.Packages[m.Id];
            Admission.Qualify(m, package, package.Commit, package.Tree, package.Version, previous.Snapshot.Packages, store);
            Wire.Require(FindRelease(m, package.Version)?.Digest == package.Digest, "Unrecoverable release.");
        }
    }

    public Approval? GetApproval(Snapshot snapshot)
    {
        var candidate = new Approval(policy.Scope, request.Key, snapshot.Identity, request.PolicyHash, "lab-only");
        if (fault == "A09") return candidate with { Snapshot = Wire.Hash("unrelated") };
        if (fault == "approval-missing") return null;
        // These receipts have authority only in the disposable provider.
        var path = $"approvals/{request.Key}.json";
        Once(store, path, candidate);
        return store.Read<Approval>(path);
    }

    public Selection Selected()
    {
        var recorded=store.Read<Selection>(Active);
        return qualification?.Observe(recorded) ?? recorded;
    }
    public void SetBarrier(bool closed) => store.Put(Closed, closed, true);
    public bool BarrierClosed() => store.Read<bool>(Closed);
    public void Select(long expectedGeneration, Snapshot snapshot)
    {
        Wire.Require(BarrierClosed() && Selected().Generation == expectedGeneration && snapshot.Scope == policy.Scope,
            "Activation precondition changed.");
        if (fault == "A06") throw new InvalidDataException("Wrong snapshot scope.");
        var target = new Selection(expectedGeneration + 1, snapshot);
        // Reconcile a previously committed native activation whose local
        // observation was lost before starting another generation.
        if (qualification != null)
        {
            var observed = Selected();
            if (store.Read<Selection>(Active).Generation != observed.Generation)
                store.Put(Active,observed,true);
        }
        qualification?.Activate(target);
        store.Put(Active, target, true);
        point("selection-written");
    }
    public void Adopt(Consumer consumer, Selection selection)
    {
        Wire.Require(BarrierClosed() && Wire.Hash(Selected()) == Wire.Hash(selection), "Unexpected consumer admission.");
        if (consumer.Id == "editor" && fault == "F05") throw new InvalidDataException("Restoration of Editor blocked.");
        if (consumer.Id == "editor" && fault == "D06") return;
        string path = $"consumers/{consumer.Id}.json";
        var observation = Fixture.Measure(store, consumer, selection);
        if (consumer.Id == "sdk" && fault == "A07") observation["engine"] = "wrong-abi";
        qualification?.Adopt(consumer, selection);
        store.Put(path, observation, true);
        point("adopted/" + consumer.Id);
    }

    public bool Using(Consumer consumer, Selection selection) =>
        Wire.Hash(store.Read<Dictionary<string,string>>($"consumers/{consumer.Id}.json")) ==
        Wire.Hash(Fixture.Measure(store, consumer, selection)) && (qualification?.Using(consumer, selection) ?? true);
    public void VerifyActivation(Selection selection)
    {
        Wire.Require(Wire.Hash(Selected()) == Wire.Hash(selection) &&
            policy.Consumers.All(c => Using(c, selection)), "Effective inputs differ.");
        qualification?.Verify(selection);
    }
}

public interface IQualification
{
    Package Build(Target member, GitPlan plan, bool integrated, IReadOnlyDictionary<string,Package> dependencies);
    void Activate(Selection selection);
    Selection Observe(Selection recorded);
    void Adopt(Consumer consumer, Selection target);
    bool Using(Consumer consumer, Selection target);
    void Verify(Selection selection);
}
