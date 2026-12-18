using Campaign;
using System.Security.Cryptography;
using System.Text.Json;
using Vaw.Deployment;

namespace HostedTests;

internal static class WorkerTests
{
    // The destinations outlive worker instances. The worker only sees their interfaces.
    sealed class Lab : IHostedDeploymentInstallation, IGitHubApi
    {
        public HostedDeploymentApproval? DeploymentApproval { get; set; }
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
        public bool CandidatePassed, WaitingForPrerequisite;
        public DateTimeOffset WorkflowStarted = DateTimeOffset.UtcNow.AddMinutes(-26);
        public readonly List<(string Member, bool Post, int Run)> GateRuns = [];
        public int Publishing => Policy.Members.Count(m => m.RetainRelease == null);

        public Lab(string fault = "", bool cli = false, bool retain = false)
        {
            Fault = fault;
            Target[] targets = [Fixture.Member("engine"), Fixture.Member("lib"),
                Fixture.Member("inspector","lib"), Fixture.Member("editor","engine","inspector","lib")];
            targets = targets.Select(t => t with
            {
                Checks = retain || fault == "ci" && t.Id == "engine" ? [new("build", "61", Workflow)] : [],
                CiExemption = retain || fault == "ci" && t.Id == "engine" ? "" : "Independent Actions protocol suite",
                SourceBranch = retain && t.Id is "lib" or "inspector" ? "main" : t.SourceBranch,
                RetainRelease = retain && t.Id is "lib" or "inspector"
                    ? new(t.Id + "-1.0", "v1.0", "1.0", Sha("tag/" + t.Id)) : null!,
                Remote = "sample/" + t.Id
            }).ToArray();
            Binding = new("deployment/github/1", "suite", "abc", 123, 42,
                targets.Select((t, i) => new HostedMember(t.Id, new(10 + i, "sample", t.Id),
                    t.Checks.Length == 0 ? [] : [new(51, Workflow, Sha(Workflow), 61,
                        "workflow_dispatch", "workflow_dispatch", new() { ["stage"] = "candidate" },
                        new() { ["stage"] = "integrated" })], null, [])).ToArray());
            var recipe = cli ? DeploymentWorker.CliBindingPath(Fixture.Scope) : GitHubBinding.RecipePath;
            if (cli)
            {
                Files.Put(recipe, new GitHubCliBinding("deployment/github-cli/1", Binding.Scope, Binding.ActorId,
                    Binding.Members));
            }
            else Files.Put(recipe, Binding);
            Policy = new("deployment/1", "suite", "workspace", 1, targets,
                targets.Select(t => new Consumer(t.Id, [t.Id, ..t.DependsOn])).ToArray(),
                [new(recipe, Files.Pin(recipe).Sha256)],
                2, 900, Admission.RequiredEffects, targets.Select(t => t.Id).ToArray());
            Dictionary<string,Package> packages = [];
            List<Source> sources = [];
            foreach (var target in Admission.Order(Policy))
            {
                var id = target.Id;
                Directory.CreateDirectory(Path.Combine(Files.Resolve(target.Repository), ".git"));
                var basis = Sha("base/" + id);
                var pin = target.RetainRelease;
                var head = pin == null ? Sha("head/" + id) : basis;
                sources.Add(new(id, head, basis, pin?.Version ?? "2.0", "delivery/test"));
                var old = Fixture.Pack(Files, target, pin?.Commit ?? basis, Sha("old-tree/" + id), "1.0",
                    target.DependsOn.ToDictionary(d => d, d => packages[d].Digest), target.Tests, "prior");
                var proof = old.Builds.Single();
                var resolved = target.DependsOn.ToDictionary(d => d, d => new DependencyUse(
                    packages[d].Version, packages[d].Commit, packages[d].Builds.Single().Artifacts, proof.Evidence));
                packages[id] = old with { Builds = [proof with { Resolved = resolved }] };
                Repos.Add(id, new(this, id, basis, head));
            }
            Prior = new(4, new(Policy.Scope, Wire.Hash(Policy), packages));
            Request = new("worker", 1, Wire.Hash(Policy), Prior.Generation, Prior.Snapshot.Identity, sources.ToArray());
            Fixture.Seed(Files, Policy, Request, Prior);
            if (cli) Binding = GitHubBinding.Load(Files, Policy, Fixture.Scope);
            Installation = new(Files, Policy, Request, "", _ => {});
        }

        public DeploymentWorker Start()
        {
            var effects = new GitHubEffects(Files, Policy, Request, Prior, this, Binding, this,
                (_, t) => Repos[t.Id], (_, _, _) => new Publisher(this),
                Binding.Contract == "deployment/github-cli/1" ? Fixture.Scope : null);
            return new(Files, Fixture.Scope, Policy, Request, effects);
        }

        public State Execute(string action)
        {
            using var worker = Start();
            return worker.RunAsync(action, worker.Inspect().Digest, CancellationToken.None).GetAwaiter().GetResult();
        }

        public Package Build(Target target, GitPlan git, bool integrated, IReadOnlyDictionary<string,Package> dependencies)
        {
            Assert.That(target.RetainRelease == null, "Rebuilt retained package.");
            var product = Installation.Build(target, git, integrated, dependencies);
            if (Fault == "missing") return product;
            foreach (var d in target.DependsOn)
                Assert.That(dependencies[d].Commit == (Policy.Members.Single(m => m.Id == d).RetainRelease?.Commit ??
                    (integrated ? Repos[d].Result : Repos[d].Head)),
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
                Assert.That(Published.Count == Publishing && !PublishedEarly, "Activation before full publication.");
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
            if (Publishing == 4 && (Fault != "ci" || r != new HostedRepository(10, "sample", "engine")))
                throw new Exception("Unexpected CI repository.");
            var id = Binding.Members.Single(m => m.Repository == r).Member;
            var git = Repos[id];
            bool unchanged = Policy.Members.Single(m => m.Id == id).RetainRelease != null;
            if (method == HttpMethod.Post && path == "actions/workflows/51/dispatches")
            {
                var payload = JsonSerializer.SerializeToElement(body);
                string branch = payload.GetProperty("ref").GetString()!;
                bool post = payload.GetProperty("inputs").GetProperty("stage").GetString() == "integrated";
                Assert.That(branch == (unchanged || post ? "main" : "delivery/test") &&
                    !GateRuns.Any(x => x.Member == id && x.Post == post) &&
                    git.Pushed == !unchanged && git.Merges == (post && !unchanged ? 1 : 0),
                    "Wrong stage or duplicate workflow dispatch.");
                Dispatched.Add(branch);
                int assigned = 71 + GateRuns.Count;
                GateRuns.Add((id, post, assigned));
                return JsonSerializer.SerializeToElement(new { workflow_run_id = assigned });
            }
            if (method != HttpMethod.Get) throw new Exception("Unexpected CI mutation.");
            if (unchanged && path == "git/ref/heads/main")
                return JsonSerializer.SerializeToElement(new { @ref = "refs/heads/main",
                    @object = new { type = "commit", sha = Fault == "moved-base" ? Sha("late") : git.Head } });
            if (path == "actions/workflows/51")
                return JsonSerializer.SerializeToElement(new { id = 51, path = Workflow, state = "active" });
            if (path == $"contents/{Workflow}?ref={git.Head}" || path == $"contents/{Workflow}?ref={git.Result}")
                return JsonSerializer.SerializeToElement(new { sha = Sha(Workflow) });

            // The source run stays addressable even after the simulated merge.
            foreach (var (_, post, run) in GateRuns.Where(g => g.Member == id))
            {
                string branch = unchanged || post ? "main" : "delivery/test";
                string sha = post ? git.Result : git.Head;
                string status = post || CandidatePassed || id != "engine" ? "completed" : "in_progress";
                string? conclusion = status != "completed" ? null : Fault == "red" && id == "lib" ? "failure" : "success";
                if (path == $"actions/runs/{run}")
                    return JsonSerializer.SerializeToElement(new
                    {
                        id = run, workflow_id = 51, path = Workflow, @event = "workflow_dispatch",
                        head_sha = sha, head_branch = branch, actor = new { id = 42 }, run_attempt = 1,
                        repository = new { id = r.Id }, head_repository = new { id = r.Id },
                        check_suite_id = run + 10, status, conclusion, run_started_at = WorkflowStarted
                    });
                if (WaitingForPrerequisite && status == "in_progress" &&
                    path == $"actions/runs/{run}/jobs?filter=latest&per_page=100&page=1")
                    return JsonSerializer.SerializeToElement(new { total_count = 1,
                        jobs = new[] { new { name = "ci / prerequisites", status = "in_progress" } } });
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
        public readonly string Result = basis == head ? basis : Sha("real/" + id);
        public int Merges;
        public bool Pushed;
        public string? Undo;
        Pull? pull;
        public string ResolveSource(string branch) => Head;
        public GitPlan Prepare(string branch, string topic, string sha, string strategy, string operation)
            => new(branch, topic, strategy, operation, basis, Head, [Head], [], Head, Sha("tree/" + id));
        public string Push(GitPlan p) { Pushed = true; return Head; }
        public GitObservation Observe(GitPlan p)
            => new(Undo ?? (Merges == 0 ? basis : Result), Pushed ? Head : null, Pushed, basis == Head || Merges > 0,
                Undo != null, Undo);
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
        public Release? CurrentRelease(Target m)
        {
            var current = lab.Installation.CurrentRelease(m);
            if (m.Id == "lib" && lab.Fault == "changed-tag" && lab.Published.Count > 0)
                return current! with { Target = Sha("foreign") };
            if (m.Id == "lib" && lab.Fault == "swapped") return current! with { Id = "another" };
            return lab.Fault == "moved" && lab.Published.Contains(m.Id) ? null : current;
        }
        public Release? FindRelease(Target m, string version)
        {
            Assert.That(m.RetainRelease == null, "Retained member entered publication or compensation.");
            return lab.Installation.FindRelease(m, version);
        }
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
            if (lab.Prepared.Count != lab.Publishing) lab.PublishedEarly = true;
            if (lab.Published.Contains(m.Id)) return;
            if (lab.Fault == "second" && lab.Published.Count == 1) throw new RetryLater("Transport interruption.");
            lab.Installation.Publish(m,p);
            lab.Published.Add(m.Id);
            if (lab.Fault == "lost-publication") throw new RetryLater("Lost publication reply.");
        }
        public void RestoreRelease(Target m, Package p, Release? prior)
        {
            Assert.That(m.RetainRelease == null, "Attempted to withdraw an existing release.");
            lab.Installation.RestoreRelease(m, p, prior);
        }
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

    static void ResumeActions(bool prerequisite = false)
    {
        var lab = new Lab("ci") { WaitingForPrerequisite = prerequisite };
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
        var wait = paused.CiWaits?["pre/engine/0"];
        Assert.That(paused.Status == "CI_PENDING" && paused.NextCiPollAt != null &&
            wait is { Run: "71", Attempt: 1 } && (prerequisite
                ? wait.Kind == "workflow_running" && wait.Deadline == lab.WorkflowStarted.AddHours(6) &&
                  paused.Checks["pre/engine/0"].Length == 0
                : wait.Kind == "running" && paused.Checks["pre/engine/0"].Single() is
                    { Running: true, Run: "71", Hosted.CheckId: 101 }) &&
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

    static void CheckAuthority(Lab lab, RSA rsa)
    {
        var root = Assert.Scratch("release-policy");
        var policies = Path.Combine(root, "policies");
        var release = Path.Combine(Directory.CreateDirectory(Path.Combine(policies, "deployment")).FullName, "owner-release");
        var freezes = Path.Combine(policies, "frozen-capabilities");
        var freeze = Path.Combine(freezes, "deployment");
        const string header = "VAW deployment/1\nreleased\n54dd185229fc3960d0c48ff65e359c1e662421c5\n";
        string record = header + root + "\n";
        File.WriteAllText(release, record);
        Assert.That(!HostedAuthority.Released(root), "A missing freeze directory must fail closed.");
        Directory.CreateDirectory(freezes);
        File.WriteAllText(Path.Combine(freezes, "workspace-deployment"), "legacy");
        foreach (var invalid in new[] { "", record.TrimEnd(), record.Replace("\n", "\r\n"), "\uFEFF" + record,
            header + root + "-copy\n", record.Replace("released", "RELEASED"), new string('x', 4097) })
        {
            File.WriteAllText(release, invalid);
            Assert.That(!HostedAuthority.Released(root), "Malformed owner decision.");
        }
        File.WriteAllText(release, record);
        Assert.That(HostedAuthority.Released(root) && !HostedAuthority.Released(".") &&
            !HostedAuthority.Released(root + Path.DirectorySeparatorChar), "Require the canonical runtime.");
        if (OperatingSystem.IsWindows())
        {
            File.WriteAllText(release, header + root.ToUpperInvariant() + "\n");
            Assert.That(HostedAuthority.Released(root), "Windows path comparison must ignore case.");
            File.WriteAllText(release, record);
        }
        Directory.CreateDirectory(freeze);
        Assert.That(!HostedAuthority.Released(root), "A directory freeze also wins.");
        Directory.Delete(freeze);

        var sha = lab.Policy.Recipes.Single().Sha256;
        var approval = new HostedDeploymentApproval(root, lab.Policy.Scope, Wire.Hash(lab.Request), sha);
        lab.DeploymentApproval = approval;
        var capability = new HostedAuthority(lab.Files, lab.Policy, lab.Request, lab, sha);
        var repo = lab.Binding.Members.First().Repository;
        int minted = 0, sent = 0;
        Task<HttpResponseMessage> Reply(HttpRequestMessage message, CancellationToken _)
        {
            bool mint = message.RequestUri!.AbsolutePath.EndsWith("/access_tokens", StringComparison.Ordinal);
            if (mint) minted++; else sent++;
            var body = mint ? JsonSerializer.SerializeToUtf8Bytes(new
            {
                permissions = new { contents = "write", metadata = "read" },
                repositories = new[] { new { id = repo.Id, full_name = repo.FullName } },
                token = "offline-fixture", expires_at = DateTimeOffset.UtcNow.AddMinutes(45)
            }) : "{}"u8.ToArray();
            return Task.FromResult(new HttpResponseMessage(System.Net.HttpStatusCode.Created)
                { Content = new ByteArrayContent(body) });
        }
        using var api = GitHubTransport.Offline(lab.Binding.ClientId, lab.Binding.InstallationId, rsa,
            lab.Binding.Members.Select(m => m.Repository), TimeProvider.System, Reply, capability);
        var effects = new GitHubEffects(lab.Files, lab.Policy, lab.Request, lab.Prior, lab, lab.Binding, api,
            (_, target) => lab.Repos[target.Id], (_, _, _) => new Publisher(lab));
        void Check() => effects.Guard(lab.Policy, lab.Request, "publish/engine");
        void Write() => api.Send(repo, HttpMethod.Post, "releases", new { });
        Assert.Reject<UnauthorizedAccessException>(Write);
        foreach (var invalid in new HostedDeploymentApproval?[] { null, approval with { Scope = "other" },
            approval with { RequestSha256 = Wire.Hash("other") }, approval with { BindingSha256 = Wire.Hash("other") } })
        {
            lab.DeploymentApproval = invalid;
            Assert.Reject<UnauthorizedAccessException>(Check);
        }
        lab.DeploymentApproval = approval;
        Assert.Reject<UnauthorizedAccessException>(() =>
            api.Guard(lab.Policy, lab.Request with { Attempt = 2 }, "run"));
        Assert.Reject<UnauthorizedAccessException>(() => api.Guard(lab.Policy, lab.Request, "delete"));
        Assert.That(minted == 0 && sent == 0, "No authentication before installation authority.");
        Check();
        Write();
        Assert.That(minted == 1 && sent == 1, "An admitted operation can use the simulated transport.");
        File.Delete(release);
        Assert.Reject<UnauthorizedAccessException>(Write);
        File.WriteAllText(release, record);
        lab.DeploymentApproval = null;
        Assert.Reject<UnauthorizedAccessException>(Write);
        lab.DeploymentApproval = approval;
        Assert.Reject<UnauthorizedAccessException>(() => api.SendWithIntent(repo, HttpMethod.Post, "releases",
            new { }, () => File.WriteAllText(freeze, "revoked")));
        Assert.Reject<UnauthorizedAccessException>(Check);
        Assert.That(minted == 1 && sent == 1, "Cached tokens or a recorded intent cannot bypass revocation.");
        using var worker = DeploymentWorker.OpenAuthorized(lab.Files, Fixture.Scope, lab.Policy, lab.Request, lab, rsa, sha);
        Assert.Reject<UnauthorizedAccessException>(() => worker.RunAsync("run", "", default).GetAwaiter().GetResult());
        Assert.That(!lab.Files.Exists("Recovery/deployment/writer.lock") && worker.Inspect().Attempt == null,
            "A revoked operation cannot acquire a writer or start a journal.");
        File.Delete(freeze);
        CheckCliAuthority(root, rsa);
    }

    static void CheckCliAuthority(string root, RSA rsa)
    {
        Assert.That(DeploymentWorker.CliBindingPath(".governance") == ".governance/state/deployment-config/github.json" &&
            DeploymentWorker.CliBindingPath(Fixture.Scope) == "workspace/.governance/state/deployment-config/github.json",
            "CLI binding belongs to the installation.");
        Assert.Reject<InvalidDataException>(() => DeploymentWorker.CliBindingPath("../.governance"));
        Assert.Reject<InvalidDataException>(() => DeploymentWorker.CliBindingPath("other"));
        var lab = new Lab(cli: true);
        var recipe = lab.Policy.Recipes.Single();
        var binding = lab.Files.Read<GitHubCliBinding>(recipe.Path);
        DeploymentWorker.ValidateCliBinding(lab.Files, Fixture.Scope, lab.Policy, binding.AccountId);
        Assert.Reject<InvalidDataException>(() => DeploymentWorker.ValidateCliBinding(lab.Files, Fixture.Scope,
            lab.Policy, binding.AccountId + 1));
        Assert.Reject<InvalidDataException>(() => DeploymentWorker.OpenAuthorized(lab.Files, Fixture.Scope,
            lab.Policy, lab.Request, lab, rsa, recipe.Sha256));
        Assert.Reject<InvalidDataException>(() => DeploymentWorker.OpenAuthorizedCli(lab.Files, Fixture.Scope,
            lab.Policy, lab.Request, lab, Wire.Hash("unapproved")));
        using (var worker = DeploymentWorker.OpenAuthorizedCli(lab.Files, Fixture.Scope, lab.Policy,
            lab.Request, lab, recipe.Sha256))
        {
            Assert.Reject<UnauthorizedAccessException>(() =>
                worker.RunAsync("run", worker.Inspect().Digest, default).GetAwaiter().GetResult());
            Assert.That(worker.Inspect().Attempt == null && !lab.Files.Exists("Recovery/deployment/writer.lock"),
                "A local CLI binding grants neither a writer nor a credential.");
        }

        var approval = new HostedDeploymentApproval(root, lab.Policy.Scope, Wire.Hash(lab.Request), recipe.Sha256);
        lab.DeploymentApproval = approval;
        var authority = new HostedAuthority(lab.Files, lab.Policy, lab.Request, lab, recipe.Sha256, Fixture.Scope);
        var repo = binding.Members.First().Repository;
        int tokens = 0, writes = 0;
        Task<HttpResponseMessage> Reply(HttpRequestMessage message, CancellationToken _)
        {
            if (message.Method == HttpMethod.Post) writes++;
            object result = message.RequestUri!.AbsolutePath switch
            {
                "/user" => new { id = binding.AccountId, type = "User" },
                var path when path == "/repos/" + repo.FullName => new { id = repo.Id, full_name = repo.FullName },
                _ => new { }
            };
            return Task.FromResult(new HttpResponseMessage(System.Net.HttpStatusCode.OK)
                { Content = new ByteArrayContent(JsonSerializer.SerializeToUtf8Bytes(result)) });
        }
        using var api = GitHubTransport.OfflineCli(binding.AccountId,
            binding.Members.Select(m => m.Repository), TimeProvider.System, _ => { tokens++; return "fixture"; },
            Reply, authority);
        void Write() => api.Send(repo, HttpMethod.Post, "releases", new { });
        Assert.Reject<UnauthorizedAccessException>(Write);
        Assert.That(tokens == 0, "Disallow credential access before action approval.");
        api.Guard(lab.Policy, lab.Request, "publish/engine");
        Write();
        lab.DeploymentApproval = null;
        Assert.Reject<UnauthorizedAccessException>(Write);
        Assert.That(tokens == 1 && writes == 1, "Revocation must precede further CLI authentication.");
        lab.DeploymentApproval = approval;
        Assert.Reject<UnauthorizedAccessException>(() => api.SendWithIntent(repo, HttpMethod.Post, "releases", new { },
            () => lab.Files.Put(recipe.Path, binding with { AccountId = 99 }, true)));
        Assert.That(writes == 1, "A changed CLI recipe blocks an already prepared mutation.");
        Assert.Reject<InvalidDataException>(() => DeploymentWorker.ValidateCliBinding(lab.Files, Fixture.Scope,
            lab.Policy, binding.AccountId));
        lab.Files.Put(recipe.Path, binding, true);
        Completed(lab, lab.Execute("run"));
        Assert.That(lab.Execute("rollback").Status == "ROLLED_BACK" &&
            lab.Selected().Snapshot.Identity == lab.Prior.Snapshot.Identity,
            "CLI workspace simulation must restore the exact approved snapshot.");
    }

    static void RetainedReleases()
    {
        var lab = new Lab(cli: true, retain: true);
        var lib = lab.Policy.Members.Single(m => m.Id == "lib");
        var src = lab.Request.Sources.Single(s => s.Id == lib.Id);
        foreach (var bad in new[] { src with { Head = Sha("moved") }, src with { Version = "2.0" } })
        {
            var request = lab.Request with { Sources = lab.Request.Sources.Select(s => s == src ? bad : s).ToArray() };
            Assert.Reject<InvalidDataException>(() => Admission.Validate(lab.Policy, request, lab.Files));
        }
        foreach (var invalid in new[] { lib with { Checks = [], CiExemption = "skip" },
            lib with { DependsOn = ["engine"] }, lib with { SourceBranch = "topic" },
            lib with { RetainRelease = lib.RetainRelease! with { Tag = "v2.0" } } })
            Assert.Reject<InvalidDataException>(() => Admission.Order(lab.Policy with
            {
                Members = lab.Policy.Members.Select(m => m.Id == lib.Id ? invalid : m).ToArray()
            }));

        using (var worker = lab.Start())
        {
            using var stop = new CancellationTokenSource();
            Assert.Reject<OperationCanceledException>(() => worker.RunAsync("run", worker.Inspect().Digest,
                stop.Token, new StopWhenWaiting(stop, "CI_PENDING")).GetAwaiter().GetResult());
            var paused = worker.Inspect().Attempt!;
            Assert.That(lab.GateRuns.Select(r => r.Member).SequenceEqual(["engine", "lib", "inspector"]) &&
                paused.CiWaits!.Values.All(w => w.Member == "engine") && lab.Published.Count == 0,
                "A pending producer must defer only its consumers and their clocks.");
        }
        lab.CandidatePassed = true;
        var result = lab.Execute("resume");
        Assert.That(result.Status == "COMPLETED", result.Status + " " + result.Error);
        Assert.That(result.Integrated.Count == 4 && result.Releases.Count == 4 &&
            result.Drafts?.Count == 2 && lab.Published.SequenceEqual(["engine", "editor"]) &&
            lab.GateRuns.Count == 8, "Expected two publications and eight distinct workflow dispatches.");
        foreach (var id in new[] { "lib", "inspector" })
        {
            var prior = lab.Prior.Snapshot.Packages[id];
            var git = lab.Repos[id];
            Assert.That(!git.Pushed && git.Merges == 0 && git.Head != prior.Commit &&
                result.Checks["pre/" + id + "/0"].Single().Head == git.Head &&
                result.Checks["post/" + id + "/0"].Single().Head == git.Head &&
                Wire.Hash(result.Candidates[id]) == Wire.Hash(prior) &&
                Wire.Hash(lab.Selected().Snapshot.Packages[id]) == Wire.Hash(prior) &&
                Wire.Hash(result.Releases[id]) == Wire.Hash(result.PreviousReleases[id]),
                "The selected tagged package must survive both CI gates unchanged.");
        }
        var undone = lab.Execute("rollback");
        Assert.That(undone.Status == "ROLLED_BACK" && !lab.BarrierClosed() &&
            lab.Selected().Snapshot.Identity == lab.Prior.Snapshot.Identity &&
            lab.Repos["lib"].Undo == null && lab.Repos["inspector"].Undo == null &&
            lab.Repos["engine"].Undo != null && lab.Repos["editor"].Undo != null,
            "Rollback must only compensate changed members. " + undone.Error);

        var swapped = new Lab("swapped", retain: true) { CandidatePassed = true };
        Assert.That(swapped.Execute("run").Status == "BLOCKED" && swapped.Repos.Values.All(g => !g.Pushed),
            "Release ID substitution must block before any push.");
        var red = new Lab("red", retain: true) { CandidatePassed = true };
        Assert.That(red.Execute("run").Status == "CI_FAILED" && red.GateRuns.Count == 2 &&
            red.Repos.Values.All(g => g.Merges == 0), "Failed retained CI cannot admit dependents.");
        var moved = new Lab("moved-base", retain: true) { CandidatePassed = true };
        Assert.That(moved.Execute("run").Status == "BLOCKED" && moved.GateRuns.All(g => g.Member == "engine"),
            "A changed retained ref must not dispatch a different revision.");
        var changed = new Lab("changed-tag", retain: true) { CandidatePassed = true };
        Assert.That(changed.Execute("run").Status == "RECOVERY_REQUIRED" && changed.Published.Count == 1,
            "Tag drift after the first publication must stop the second.");
        Assert.That(changed.Execute("rollback").Status == "RECOVERY_REQUIRED" && changed.BarrierClosed(),
            "External tag drift must keep admission closed after compensation.");
        changed.Fault = "";
        Assert.That(changed.Execute("resume").Status == "ROLLED_BACK" && !changed.BarrierClosed(),
            "Recheck existing releases before completing recovery.");
    }

    public static void Run()
    {
        RetainedReleases();
        var lab = new Lab();
        using var rsa = RSA.Create(2048);
        CheckAuthority(lab, rsa);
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
        ResumeActions(prerequisite: true);
    }
}
