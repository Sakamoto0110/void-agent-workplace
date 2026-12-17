using Campaign;
using System.Security.Cryptography;
using System.Text.Json;
using Vaw.Deployment;

namespace HostedTests;

internal static class WorkerTests
{
    // The destinations outlive worker instances. The worker only sees their interfaces.
    sealed class Lab : IDeploymentInstallation, IGitHubApi
    {
        public readonly Store Files = new(Assert.Scratch("worker"));
        public readonly Policy Policy;
        public readonly Request Request;
        public readonly GitHubBinding Binding;
        public readonly Selection Prior;
        public readonly Simulator Installation;
        public readonly Dictionary<string, RemoteGit> Repos = [];
        public readonly Dictionary<string, Release> Prepared = [];
        public readonly List<string> Published = [];
        public string Fault;
        public bool Pending;
        public bool PublishedEarly;
        const string Workflow = ".github/workflows/build.yml";
        public readonly List<string> Dispatched = [];
        public bool CandidatePassed;

        public Lab(string fault = "")
        {
            Fault = fault;
            Target[] targets = [Fixture.Member("engine"), Fixture.Member("lib"),
                Fixture.Member("inspector","lib"), Fixture.Member("editor","engine","inspector","lib")];
            targets = targets.Select(t => t with
            {
                Checks = fault == "ci" && t.Id == "engine" ? [new("build", "61", Workflow)] : [],
                CiExemption = fault == "ci" && t.Id == "engine" ? "" : "Independent Actions protocol suite",
                Remote = "sample/" + t.Id
            }).ToArray();
            Binding = new("deployment/github/1", "suite", "abc", 123, 42,
                targets.Select((t, i) => new HostedMember(t.Id, new(10 + i, "sample", t.Id),
                    t.Checks.Length == 0 ? [] : [new(51, Workflow, Sha(Workflow), 61,
                        "workflow_dispatch", "workflow_dispatch", new() { ["stage"] = "candidate" },
                        new() { ["stage"] = "integrated" })], null, [])).ToArray());
            Files.Put(GitHubBinding.RecipePath, Binding);
            Policy = new("deployment/1", "suite", "workspace", 1, targets,
                targets.Select(t => new Consumer(t.Id, [t.Id, ..t.DependsOn])).ToArray(),
                [new(GitHubBinding.RecipePath, Files.Pin(GitHubBinding.RecipePath).Sha256)],
                2, 900, Admission.RequiredEffects, targets.Select(t => t.Id).ToArray());
            Dictionary<string,Package> packages = [];
            List<Source> sources = [];
            foreach (var target in Admission.Order(Policy))
            {
                var id = target.Id;
                Directory.CreateDirectory(Path.Combine(Files.Resolve(target.Repository), ".git"));
                var basis = Sha("base/" + id);
                var head = Sha("head/" + id);
                sources.Add(new(id, head, basis, "2.0", "delivery/test"));
                packages[id] = Fixture.Pack(Files, target, basis, Sha("old-tree/" + id), "1.0",
                    target.DependsOn.ToDictionary(d => d, d => packages[d].Digest), target.Tests, "prior");
                Repos.Add(id, new(this, id, basis, head));
            }
            Prior = new(4, new(Policy.Scope, Wire.Hash(Policy), packages));
            Request = new("worker", 1, Wire.Hash(Policy), Prior.Generation, Prior.Snapshot.Identity, sources.ToArray());
            Fixture.Seed(Files, Policy, Request, Prior);
            Installation = new(Files, Policy, Request, "", _ => {});
        }

        public DeploymentWorker Start()
        {
            var effects = new GitHubEffects(Files, Policy, Request, Prior, this, Binding, this,
                (_, t) => Repos[t.Id], (_, _, _) => new Publisher(this));
            return new(Files, Fixture.Scope, Policy, Request, effects);
        }

        public State Execute(string action)
        {
            using var worker = Start();
            return worker.RunAsync(action, worker.Inspect().Digest, CancellationToken.None).GetAwaiter().GetResult();
        }

        public Package Build(Target target, GitPlan git, bool integrated, IReadOnlyDictionary<string,Package> dependencies)
        {
            var product = Installation.Build(target, git, integrated, dependencies);
            if (Fault == "missing") return product;
            foreach (var d in target.DependsOn)
                Assert.That(dependencies[d].Commit == (integrated ? Repos[d].Result : Repos[d].Head),
                    "Build must consume its phase's exact commit.");
            var proof = product.Builds.Single();
            var observed = target.DependsOn.ToDictionary(id => id, id =>
            {
                var dependency = dependencies[id];
                var input = (Fault == "bytes" ? Prior.Snapshot.Packages[id] : dependency).Builds.Single().Artifacts;
                return new DependencyUse(Fault == "old" ? "1.0" : dependency.Version, dependency.Commit, input,
                    proof.Evidence);
            });
            return product with { Builds = [proof with { Resolved = observed }] };
        }

        public void Guard(Policy p, Request r, string action) => Installation.Guard(p, r, action);
        public void CheckRecoverable(Selection prior) => Installation.CheckRecoverable(prior);
        public Approval? GetApproval(Snapshot target) => Installation.GetApproval(target);
        public Selection Selected() => Installation.Selected();
        public void Select(long expected, Snapshot next)
        {
            if (next.Identity != Prior.Snapshot.Identity)
                Assert.That(Published.Count == 4 && !PublishedEarly, "Activation before full publication.");
            Installation.Select(expected, next);
        }
        public void SetBarrier(bool closed) => Installation.SetBarrier(closed);
        public bool BarrierClosed() => Installation.BarrierClosed();
        public void Adopt(Consumer c, Selection target) => Installation.Adopt(c, target);
        public bool Using(Consumer c, Selection target) => Installation.Using(c, target);
        public void VerifyActivation(Selection target) => Installation.VerifyActivation(target);
        public JsonElement Send(HostedRepository r, HttpMethod method, string path, object? body = null,
            CancellationToken cancellationToken = default, bool allowMissing = false)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (Fault != "ci" || r != new HostedRepository(10, "sample", "engine"))
                throw new Exception("Unexpected CI repository.");
            var engine = Repos["engine"];
            if (method == HttpMethod.Post && path == "actions/workflows/51/dispatches")
            {
                var payload = JsonSerializer.SerializeToElement(body);
                string branch = payload.GetProperty("ref").GetString()!;
                bool post = branch == "main";
                Assert.That((post || branch == "delivery/test") && !Dispatched.Contains(branch) &&
                    payload.GetProperty("inputs").GetProperty("stage").GetString() == (post ? "integrated" : "candidate")
                    && engine.Pushed && engine.Merges == (post ? 1 : 0), "Wrong stage or duplicate workflow dispatch.");
                Dispatched.Add(branch);
                return JsonSerializer.SerializeToElement(new { workflow_run_id = post ? 72 : 71 });
            }
            if (method != HttpMethod.Get) throw new Exception("Unexpected CI mutation.");
            if (path == "actions/workflows/51")
                return JsonSerializer.SerializeToElement(new { id = 51, path = Workflow, state = "active" });
            if (path == $"contents/{Workflow}?ref={engine.Head}" || path == $"contents/{Workflow}?ref={engine.Result}")
                return JsonSerializer.SerializeToElement(new { sha = Sha(Workflow) });

            // The source run stays addressable even after the simulated merge.
            foreach (var branch in Dispatched)
            {
                bool post = branch == "main";
                int run = post ? 72 : 71;
                string sha = post ? engine.Result : engine.Head;
                string status = post || CandidatePassed ? "completed" : "in_progress";
                string? conclusion = status == "completed" ? "success" : null;
                if (path == $"actions/runs/{run}")
                    return JsonSerializer.SerializeToElement(new
                    {
                        id = run, workflow_id = 51, path = Workflow, @event = "workflow_dispatch",
                        head_sha = sha, head_branch = branch, actor = new { id = 42 }, run_attempt = 1,
                        repository = new { id = r.Id }, head_repository = new { id = r.Id },
                        check_suite_id = run + 10, status, conclusion
                    });
                if (path == $"actions/runs/{run}/jobs?filter=latest&per_page=100&page=1")
                    return JsonSerializer.SerializeToElement(new
                    {
                        total_count = 1, jobs = new[] { new { id = run + 20, name = "build", run_id = run,
                            run_attempt = 1, head_sha = sha, status, conclusion,
                            check_run_url = $"https://api.github.com/repos/{r.FullName}/check-runs/{run + 30}" } }
                    });
                if (path == $"check-runs/{run + 30}")
                    return JsonSerializer.SerializeToElement(new { id = run + 30, name = "build",
                        app = new { id = 61 }, check_suite = new { id = run + 10 }, head_sha = sha, status, conclusion });
            }
            throw new Exception("Unexpected CI read " + path);
        }
        public JsonElement Upload(HostedRepository r, long releaseId, string name, Stream content,
            CancellationToken cancellationToken = default) => throw new Exception("Unexpected upload.");
    }

    static string Sha(string name) => Wire.Hash(name)[..40];

    sealed class RemoteGit(Lab lab, string id, string basis, string head) : IHostedRepository
    {
        public readonly string Head = head;
        public readonly string Result = Sha("real/" + id);
        public int Merges;
        public bool Pushed;
        public string? Undo;
        Pull? pull;
        public string ResolveSource(string branch) => Head;
        public GitPlan Prepare(string branch, string topic, string sha, string strategy, string operation)
            => new(branch, topic, strategy, operation, basis, Head, [Head], [], Head, Sha("tree/" + id));
        public string Push(GitPlan p) { Pushed = true; return Head; }
        public GitObservation Observe(GitPlan p)
            => new(Undo ?? (Merges == 0 ? basis : Result), Pushed ? Head : null, Pushed, Merges > 0, Undo != null, Undo);
        public Pull EnsurePull(GitPlan p) => pull = new("1", Head, basis, lab.Pending ? "pending" : "ready");
        public Pull? InspectPull(GitPlan p) => pull?.State == "pending" && !lab.Pending ? pull with { State = "ready" } : pull;
        public void CloseUnmerged(GitPlan p, Pull? expected)
        {
            if (pull != null) pull = pull with { State = "closed" };
        }
        public string Integrate(GitPlan p)
        {
            Assert.That(Pushed && Merges++ == 0, "Duplicate or premature merge.");
            pull = pull! with { State = "merged" };
            if (lab.Fault == "lost-merge" && id == "inspector") throw new RetryLater("Lost merge reply.");
            return Result;
        }
        public GitPlan ConfirmIntegration(GitPlan p, string observed)
        {
            Assert.That(observed == Result, "Unexpected integration tip.");
            return p with { IntegratedSha = observed, IntegratedCommits = [observed],
                TreeSha = lab.Fault == "tree" ? Sha("drift") : p.TreeSha };
        }
        public string Rollback(GitPlan p)
        {
            Assert.That(p.IntegratedSha == Result && Undo == null, "Compensate only the observed result.");
            return Undo = Sha("compensating/" + id);
        }
        public bool VerifyRecovered(GitPlan p) => Undo != null;
    }

    sealed class Publisher(Lab lab) : IGitHubReleases
    {
        public Release? CurrentRelease(Target m) => lab.Fault == "moved" && lab.Published.Contains(m.Id)
            ? null : lab.Installation.CurrentRelease(m);
        public Release? FindRelease(Target m, string version) => lab.Installation.FindRelease(m, version);
        public Release Prepare(Target m, Package p)
        {
            Assert.That(p.Commit == lab.Repos[m.Id].Result && lab.Published.Count == 0,
                "Draft must target actual integrated commit before first publication.");
            return lab.Prepared[m.Id] = Fixture.ReleaseFor(m,p) with { Visibility = "draft" };
        }
        public Release VerifyPrepared(Target m, Package p)
        {
            var seen = FindRelease(m, p.Version) ?? lab.Prepared[m.Id];
            return lab.Fault == "asset" && m.Id == "editor" ? seen with { Assets = [] } : seen;
        }
        public void Publish(Target m, Package p)
        {
            if (lab.Prepared.Count != 4) lab.PublishedEarly = true;
            if (lab.Published.Contains(m.Id)) return;
            if (lab.Fault == "second" && lab.Published.Count == 1) throw new RetryLater("Transport interruption.");
            lab.Installation.Publish(m,p);
            lab.Published.Add(m.Id);
            if (lab.Fault == "lost-publication") throw new RetryLater("Lost publication reply.");
        }
        public void RestoreRelease(Target m, Package p, Release? prior) => lab.Installation.RestoreRelease(m, p, prior);
        public void VerifyRecovered(Target m, Package p, Release? prior, bool ticketRequired)
        {
            Wire.Require(!ticketRequired || lab.Prepared.ContainsKey(m.Id), "Missing publication receipt.");
            if (lab.Fault == "residual") throw new Uncertain("Public tag remains.");
            Assert.That(FindRelease(m, p.Version)?.Visibility != "published", "Public candidate survived recovery.");
        }
    }

    sealed class StopWhenWaiting(CancellationTokenSource stop, string status = "PR_PENDING") : IProgress<State>
    {
        public void Report(State value)
        {
            if (value.Status == status) stop.Cancel();
        }
    }

    static void Completed(Lab lab, State result)
    {
        Assert.That(result.Status == "COMPLETED", result.Status + " " + result.Error);
        Assert.That(result.Integrated.Count == 4 && result.Drafts?.Count == 4 && !lab.PublishedEarly &&
            lab.Published.SequenceEqual(Admission.Order(lab.Policy).Select(t => t.Id)), "Wrong publication set or order.");
        Assert.That(lab.Repos.All(pair => pair.Value.Merges == 1 &&
            result.Integrated[pair.Key].Commit == pair.Value.Result && result.Candidates[pair.Key].Commit == pair.Value.Head &&
            result.Receipts["merge/" + pair.Key] == pair.Value.Result), "Missing actual commit evidence.");
        lab.VerifyActivation(lab.Selected());
    }

    static void ResumeActions()
    {
        var lab = new Lab("ci");
        var engine = lab.Repos["engine"];
        using (var first = lab.Start())
        {
            using var stop = new CancellationTokenSource();
            Assert.Reject<OperationCanceledException>(() => first.RunAsync("run", first.Inspect().Digest, stop.Token,
                new StopWhenWaiting(stop, "CI_PENDING")).GetAwaiter().GetResult());
        }
        using var resumed = lab.Start();
        var view = resumed.Inspect();
        var paused = view.Attempt!;
        Assert.That(paused.Status == "CI_PENDING" && paused.NextCiPollAt != null &&
            paused.CiWaits?["pre/engine/0"] is { Kind: "running", Run: "71", Attempt: 1 } &&
            paused.Checks["pre/engine/0"].Single() is { Running: true, Run: "71", Hosted.CheckId: 101 } &&
            lab.Dispatched.SequenceEqual(["delivery/test"]) && lab.Repos.Values.All(r => r.Merges == 0) &&
            lab.Published.Count == 0, "Pending source run and wait must survive worker disposal before any merge.");

        lab.CandidatePassed = true;
        Completed(lab, resumed.RunAsync("resume", view.Digest, default).GetAwaiter().GetResult());
        var saved = resumed.Inspect().Attempt!;
        var pre = saved.Checks["pre/engine/0"].Single();
        var post = saved.Checks["post/engine/0"].Single();
        Assert.That(saved.Status == "COMPLETED" && saved.CiWaits == null && saved.NextCiPollAt == null &&
            lab.Dispatched.SequenceEqual(["delivery/test", "main"]) && engine.Head != engine.Result &&
            pre is { Run: "71", State: "success", Hosted.CheckId: 101 } && pre.Head == engine.Head &&
            pre.Hosted.CheckedSha == engine.Head &&
            post is { Run: "72", State: "success", Hosted.CheckId: 102 } && post.Head == engine.Result &&
            post.Hosted.CheckedSha == engine.Result,
            "Resume must retain the source run and journal a separate check on the observed merge.");
    }

    public static void Run()
    {
        var lab = new Lab();
        using var rsa = RSA.Create(2048);
        DeploymentWorker Open(string sha) => DeploymentWorker.Open(lab.Files, Fixture.Scope, lab.Policy,
            lab.Request, lab, rsa, sha);
        Assert.Reject<InvalidDataException>(() => Open(Wire.Hash("wrong")));
        using (var live = Open(lab.Policy.Recipes.Single().Sha256))
        {
            Assert.Reject<UnauthorizedAccessException>(() => live.RunAsync("run", "", default).GetAwaiter().GetResult());
            Assert.That(live.Inspect().Attempt == null && !lab.Files.Exists("Recovery/deployment/writer.lock"),
                "Live hold must precede a journal or writer.");
        }
        Completed(lab, lab.Execute("run"));
        var rollback = lab.Execute("rollback");
        Assert.That(rollback.Status == "ROLLED_BACK" && rollback.Reversions.Count == 4 &&
            lab.Selected().Snapshot.Identity == lab.Prior.Snapshot.Identity && !lab.BarrierClosed(),
            rollback.Status + " " + rollback.Error);
        Assert.That(lab.Execute("rollback").Status == "ROLLED_BACK", "Repeated recovery must be idempotent.");

        foreach (var fault in new[] { "old", "missing", "bytes", "tree", "asset" })
        {
            var failed = new Lab(fault);
            var state = failed.Execute("run");
            Assert.That(state.Status == "RECOVERY_REQUIRED" && failed.Published.Count == 0 &&
                failed.Selected().Snapshot.Identity == failed.Prior.Snapshot.Identity, fault + " " + state.Error);
            if (fault is "old" or "missing" or "bytes")
                Assert.That(failed.Repos.Values.All(r => !r.Pushed), "Unverified dependencies reached push.");
            if (fault == "asset") Assert.That(failed.Prepared.Count == 4, "Missing whole-set draft gate.");
        }

        foreach (var fault in new[] { "lost-merge", "lost-publication", "second" })
        {
            var interrupted = new Lab(fault);
            var state = interrupted.Execute("run");
            Assert.That(state.Status == "INTERRUPTED", fault + " " + state.Error);
            interrupted.Fault = "";
            Completed(interrupted, interrupted.Execute("resume"));
        }

        var changed = new Lab("second");
        Assert.That(changed.Execute("run").Status == "INTERRUPTED", "Expected one public release.");
        changed.Fault = "moved";
        Assert.That(changed.Execute("resume").Status == "RECOVERY_REQUIRED" && changed.Published.Count == 1,
            "A stale first release must prevent the second publication.");
        changed.Fault = "residual";
        Assert.That(changed.Execute("rollback").Status == "RECOVERY_REQUIRED" && changed.BarrierClosed(),
            "Residual external effects must block consumption.");
        changed.Fault = "";
        Assert.That(changed.Execute("resume").Status == "ROLLED_BACK" && !changed.BarrierClosed(),
            "Recovery should resume after reconciliation.");

        var paused = new Lab { Pending = true };
        using (var worker = paused.Start())
        {
            using var cancel = new CancellationTokenSource();
            Assert.Reject<OperationCanceledException>(() => worker.RunAsync("run", "", cancel.Token,
                new StopWhenWaiting(cancel)).GetAwaiter().GetResult());
            Assert.That(worker.Inspect().Attempt?.Status == "PR_PENDING", "Wait must survive a worker restart.");
            Assert.Reject<InvalidDataException>(() => worker.RunAsync("resume", Wire.Hash("stale"), default)
                .GetAwaiter().GetResult());
        }
        paused.Pending = false;
        Completed(paused, paused.Execute("resume"));
        ResumeActions();
    }
}
