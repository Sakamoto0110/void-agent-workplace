using System.Text.Json;
using Vaw.Deployment;

namespace HostedTests;

internal static class ActionTests
{
    static readonly string Basis = new('a', 40), SourceSha = new('b', 40), Tree = new('c', 40),
        Preview = new('d', 40), Merge = new('e', 40), Blob = new('f', 40);
    const string Workflow = ".github/workflows/test.yml", Topic = "deploy/test";
    static readonly HostedRepository Repo = new(11, "example", "demo");
    static readonly GitPlan Plan = new("main", Topic, "merge", "sample", Basis, SourceSha,
        [SourceSha], [Merge], Merge, Tree);
    static readonly Target Member = new("demo", "demo", "dev", Repo.FullName, "main", "merge", "demo",
        [], [new("A", "42", Workflow), new("B", "42", Workflow)], ["x64"], ["Release"], ["test"]);
    static readonly Request Request = new("test", 1, new('a', 64), 1, new('b', 64),
        [new("demo", SourceSha, Basis, "1.0.0", Topic)]);

    // Each observation uses a fresh provider. Only the store and simulated server
    // survive a restart. All routes, including mutations, are local fixtures.
    sealed class Server(string trigger = "pull_request") : IGitHubApi
    {
        readonly Store store = new(Assert.Scratch("actions"));
        public string Fault = "";
        public int Attempt = 1, Dispatches, Retries, HistoryReads;
        public bool FirstFailed, Merged, Integrated, LatestOmitsA;
        public bool BeforeJobs, OmitAssociations, OriginalBase;
        public Pull? StoredPull;
        public GitPlan? DeliveryPlan;
        public string WorkflowState = "completed";
        string Event => Integrated ? "workflow_dispatch" : trigger;
        string Sha => Integrated && Fault != "reuse" ? Merge : SourceSha;
        string Branch => Integrated || Fault == "reuse" ? "main" : Topic;
        int RunId => Integrated && Fault != "reuse" ? 72 : 71;
        bool Failed => FirstFailed && Attempt == 1;

        public CheckRun[] Observe(int retry = 0, CheckRun[]? previous = null,
            Dictionary<string, PendingWorkflow>? pending = null)
        {
            HostedWorkflow workflow = new(51, Workflow, Blob, 42, trigger, "workflow_dispatch",
                trigger == "workflow_dispatch" ? new() { ["stage"] = "candidate" } : new(),
                new() { ["stage"] = "integrated" });
            workflow.Validate();
            HostedMember binding = new("demo", Repo, [workflow], null, new());
            GitHubActions provider = new(this, binding, 23, store, Request);
            var plan = Fault == "reuse" ? Plan with { BaseSha = SourceSha, IntegratedSha = SourceSha } : DeliveryPlan ?? Plan;
            var pull = StoredPull ?? new("9", SourceSha, Basis, Merged ? "merged" : "open");
            return provider.Observe(Member, plan, Integrated, pull,
                retry, previous, CancellationToken.None, pending: pending);
        }

        static JsonElement Json(object value) => JsonSerializer.SerializeToElement(value);
        static object Side(string sha, string branch, bool foreign = false) =>
            new { sha, @ref = branch, repo = new { id = foreign ? 12 : Repo.Id } };
        object[] Associations(bool detail)
        {
            bool wrong = detail ? Fault == "pull" : Fault == "list-pull";
            if (OmitAssociations && !wrong) return [];
            return [new { number = wrong ? 10 : 9, head = Side(SourceSha, Topic), @base = Side(Basis, "main") }];
        }
        object Run(int id, bool detail = false) => new
        {
            id, workflow_id = 51, path = detail && Fault == "run-path" ? Workflow + "@other" : Workflow,
            @event = Event, head_sha = detail && Fault == "head" ? Basis : Sha, head_branch = Branch,
            repository = new { id = Repo.Id }, head_repository = new { id = detail && Fault == "fork" ? 12 : Repo.Id },
            actor = new { id = detail && Fault == "actor" ? 24 : 23 },
            triggering_actor = new { id = detail && Fault == "trigger" ? 24 : 23 },
            pull_requests = Associations(detail),
            run_attempt = Attempt, check_suite_id = 65, status = detail && Fault == "active-detail" ? "in_progress" : WorkflowState,
            created_at = "2026-12-01T12:59:00Z", run_started_at = Fault == "no-start" ? null : "2026-12-01T13:00:00Z",
            conclusion = Failed || detail && Fault == "failed-detail" ? "failure" : "success"
        };

        object Job(string name, int attempt)
        {
            int id = name == "A" ? 101 : attempt == 1 ? 102 : 103;
            return new
            {
                id, name, run_id = RunId, run_attempt = attempt, head_sha = Sha,
                check_run_url = $"https://api.github.com/repos/{(Fault == "url" ? "foreign/demo" : Repo.FullName)}/check-runs/{id + 100}",
                status = "completed", conclusion = name == "B" && FirstFailed && attempt == 1 ? "failure" : "success",
                created_at = "2026-12-01T13:00:00Z", started_at = "2026-12-01T13:01:00Z"
            };
        }

        public JsonElement Send(HostedRepository repository, HttpMethod method, string path, object? body = null,
            CancellationToken cancellationToken = default, bool allowMissing = false)
        {
            if (repository != Repo) throw new Exception("Unexpected repository.");
            if (method == HttpMethod.Post && path == "actions/workflows/51/dispatches")
            {
                Dispatches++;
                var payload = Json(body!);
                Assert.That(Event == "workflow_dispatch" && payload.GetProperty("ref").GetString() == Branch &&
                    payload.GetProperty("inputs").GetProperty("stage").GetString() == (Integrated ? "integrated" : "candidate"),
                    "Dispatch must use the admitted ref and stage inputs.");
                if (Fault == "lost-dispatch") throw new Uncertain("Lost dispatch response.");
                return Fault == "empty-dispatch" ? default : Json(new { workflow_run_id = RunId });
            }
            if (method == HttpMethod.Post && path == "actions/runs/71/rerun-failed-jobs")
            {
                Retries++;
                Assert.That(Failed && body == null, "Only failed jobs may be retried.");
                if (Fault == "lost-retry") throw new Uncertain("Lost retry response.");
                return default;
            }
            if (method != HttpMethod.Get) throw new Exception("Unexpected mutation " + path);
            if (path == "actions/workflows/51")
                return Json(new { id = 51, state = "active", path = Fault == "workflow-path" ? "other.yml" : Workflow });
            if (path == $"contents/{Workflow}?ref={Sha}") return Json(new { sha = Fault == "blob" ? Tree : Blob });
            if (path == "pulls/9") return Json(new
            {
                number = Fault == "pr-number" ? 10 : 9,
                head = Side(Fault == "pr-head" ? Tree : SourceSha, Topic, Fault == "pr-fork"),
                @base = Side(Fault == "pr-base" ? Tree : Merged && !OriginalBase ? Merge : Basis, "main", Fault == "pr-repo"),
                user = new { id = Fault == "author" ? 24 : 23 }, merged_by = new { id = Fault == "merger" ? 24 : 23 },
                merged = Merged, state = Merged && Fault != "not-closed" ? "closed" : "open",
                merge_commit_sha = Fault == "wrong-merge" ? Blob : Merged ? Merge : Fault == "pending" ? null : Preview
            });
            if (path == "git/commits/" + Preview) return Json(new
            {
                sha = Preview, tree = new { sha = Fault == "tree" ? Blob : Tree },
                parents = (Fault == "parents" ? new[] { SourceSha, Basis } : new[] { Basis, SourceSha })
                    .Select(sha => new { sha })
            });
            const string page = "&per_page=100&page=1";
            if (path == $"actions/workflows/51/runs?head_sha={Sha}&event={Event}" + page)
            {
                object[] rows = Fault == "ambiguous" ? [Run(71), Run(73)] : [Run(Fault == "replace" ? 73 : RunId)];
                return Json(new { total_count = rows.Length + (Fault == "truncated" ? 1 : 0), workflow_runs = rows });
            }
            if (path == $"actions/runs/{RunId}") return Json(Run(Fault == "replace-detail" ? 73 : RunId, true));
            if (path == $"actions/runs/{RunId}/jobs?filter=latest" + page ||
                path == $"actions/runs/{RunId}/jobs?filter=all" + page)
            {
                bool history = path.Contains("filter=all", StringComparison.Ordinal);
                if (history) HistoryReads++;
                List<object> jobs = [Job("B", Attempt)];
                if (history || !LatestOmitsA || Attempt == 1) jobs.Add(Job("A", 1));
                if (history && Attempt == 2) jobs.Add(Job("B", 1));
                if (BeforeJobs) jobs.Clear();
                return Json(new { total_count = jobs.Count, jobs });
            }
            if (path is "check-runs/201" or "check-runs/202" or "check-runs/203")
                return Json(new
                {
                    id = path == "check-runs/201" ? 201 : path == "check-runs/202" ? 202 : 203,
                    app = new { id = Fault == "app" ? 43 : 42 }, check_suite = new { id = Fault == "suite" ? 66 : 65 },
                    name = path == "check-runs/201" ? "A" : "B",
                    head_sha = Fault == "checked-sha" ? Basis : Event == "pull_request" ? Preview : Sha,
                    status = "completed", conclusion = FirstFailed && path == "check-runs/202" ? "failure" : "success"
                });
            throw new Exception("Unexpected read " + path);
        }

        public JsonElement Upload(HostedRepository repository, long releaseId, string name, Stream content,
            CancellationToken cancellationToken = default) => throw new Exception("Unexpected upload.");
    }

    sealed class Clock(DateTimeOffset now) : TimeProvider
    {
        public DateTimeOffset Now = now;
        public override DateTimeOffset GetUtcNow() => Now;
    }

    static void WorkflowPrerequisites()
    {
        var origin = DateTimeOffset.Parse("2026-12-01T13:00:00Z");
        var server = new Server("workflow_dispatch") { BeforeJobs = true, WorkflowState = "in_progress" };
        Dictionary<string, PendingWorkflow> pending = [];
        Assert.That(server.Observe(pending: pending).Length == 0 && pending.Count == 2 &&
            pending["A"] == new PendingWorkflow("71", 1, false, origin), "Do not invent jobs for active workflows.");
        var clock = new Clock(origin.AddMinutes(30));
        var state = new State { Policy = null!, Request = Request, Prior = null!, PreviousReleases = [] };
        const string key = "pre/demo/0";
        Waiting Observe(PendingWorkflow wait) => new CiMonitor(state, clock).ObserveWorkflow(Member, key, "A", wait);
        var run = pending["A"];
        Assert.That(Observe(run).Status == "CI_PENDING" && state.CiWaits![key].Deadline == origin.AddHours(6) &&
            state.CiWaits[key].Kind == "workflow_running", "A slow prerequisite is not a missing job.");
        clock.Now = origin.AddHours(6);
        Assert.That(Observe(run with { Since = clock.Now }).Status == "CI_ATTENTION",
            "Reopening a workflow cannot reset its deadline.");
        Assert.That(Observe(run with { Attempt = 2, Since = clock.Now }).Status == "CI_PENDING",
            "A confirmed new attempt needs a fresh clock.");
        pending.Clear();
        server.WorkflowState = "queued";
        Assert.That(server.Observe(pending: pending).Length == 0 && pending["A"].Queued &&
            pending["A"].Since == origin.AddMinutes(-1), "Workflow queue time must be anchored to creation.");
        pending.Clear();
        server.WorkflowState = "in_progress";
        server.Fault = "no-start";
        Assert.That(server.Observe(pending: pending).Length == 0 && pending.Count == 0,
            "An unverified workflow clock cannot extend a wait.");
        server.Fault = "";
        server.WorkflowState = "completed";
        Assert.That(server.Observe(pending: pending).Length == 0 && pending.Count == 0,
            "A finished workflow cannot defer a missing check.");
        server.BeforeJobs = false;
        var jobs = server.Observe(pending: pending);
        Assert.That(jobs.Length == 2 && jobs.All(c => c.State == "success") && pending.Count == 0 &&
            server.Dispatches == 1, "Only actual jobs pass, with one workflow dispatch.");
        new CiMonitor(state, clock).Observe(Member, key, "A", "missing", jobs[0]);
        clock.Now = clock.Now.AddMinutes(16);
        Assert.That(Observe(run).Status == "CI_ATTENTION" && state.CiWaits![key].Kind == "missing",
            "A previously observed job that disappeared must not get a workflow extension.");
    }

    static void MergedPullReadback()
    {
        // The coordinator keeps the pre-merge Pull while replacing the provisional
        // GitPlan. GitHub may then omit pull_requests from both Actions endpoints.
        // No prior retry exists, so the repeated observation must use the stored pin.
        var ready = new Pull("9", SourceSha, Basis, "ready");
        var provisional = Plan with { IntegratedCommits = [], IntegratedSha = SourceSha };
        var server = new Server { StoredPull = ready, DeliveryPlan = provisional };
        var checks = server.Observe();
        Assert.That(checks.Length == 2 && checks.All(c => c.Run == "71" && c.State == "success" &&
            c.Hosted?.PreviewSha == Preview && c.Hosted.CheckedSha == Preview), "Pin the associated PR before merge.");
        server.OmitAssociations = true;

        // An unrelated listing can yield no candidates. Invalid evidence can
        // instead be rejected explicitly, but must never produce a check.
        void Refuse(string reason)
        {
            CheckRun[] result;
            try { result = server.Observe(); }
            catch (InvalidDataException) { result = []; }
            Assert.That(result.Length == 0, "Accepted missing PR association with " + reason);
        }

        server.DeliveryPlan = Plan;
        Refuse("an open pull request");
        server.Merged = true;
        server.OriginalBase = true;
        server.DeliveryPlan = provisional;
        Refuse("a provisional plan");
        server.DeliveryPlan = Plan with { IntegratedCommits = [Blob] };
        Refuse("an unrecorded integration commit");
        server.DeliveryPlan = Plan;
        Assert.Reject<Uncertain>(() => new Server
        {
            StoredPull = ready, Merged = true, OmitAssociations = true, DeliveryPlan = Plan
        }.Observe(previous: checks));
        foreach (bool original in new[] { true, false })
        {
            server.OriginalBase = original;
            Assert.That(server.Observe().SequenceEqual(checks),
                "A confirmed merge must preserve the exact pinned run, preview and jobs.");
        }

        server.StoredPull = ready with { Head = Tree };
        Refuse("a different stored head");
        server.StoredPull = ready with { Base = Tree };
        Refuse("a different stored base");
        server.StoredPull = ready;
        server.WorkflowState = "in_progress";
        Refuse("an unfinished run");
        server.WorkflowState = "completed";
        server.FirstFailed = true;
        Refuse("a failed run");
        server.FirstFailed = false;
        server.Attempt = 2;
        Refuse("a different attempt");
        server.Attempt = 1;
        foreach (string fault in new[] { "pull", "list-pull", "replace", "replace-detail", "active-detail", "failed-detail",
            "pr-number", "pr-head", "pr-base", "pr-fork", "pr-repo", "not-closed", "author", "merger", "wrong-merge",
            "tree", "parents", "actor", "head", "fork", "app", "suite", "checked-sha" })
        {
            server.Fault = fault;
            Refuse(fault);
        }
        server.Fault = "";
        Assert.That(server.Observe().SequenceEqual(checks) && server.Dispatches == 0 && server.Retries == 0,
            "Readback must preserve the original evidence without dispatching or rerunning.");
    }

    public static void Run()
    {
        WorkflowPrerequisites();
        MergedPullReadback();
        var pr = new Server { Fault = "pending" };
        Assert.That(pr.Observe().Length == 0, "A missing preview commit is pending.");
        pr.Fault = "";
        var checks = pr.Observe();
        Assert.That(checks.Length == 2 && checks.All(c => c.State == "success" && c.Head == SourceSha &&
            c.Hosted is { Event: "pull_request", RepositoryId: 11, WorkflowId: 51 } proof &&
            proof.PreviewSha == Preview && proof.CheckedSha == Preview && proof.Tree == Tree &&
            c.StartedAt - c.QueuedAt == TimeSpan.FromMinutes(1)), "PR results must retain verified test merge evidence.");
        pr.Merged = true;
        Assert.That(pr.Observe().SequenceEqual(checks), "Readback after merge must retain the tested preview.");
        Assert.Reject<Uncertain>(() => new Server { Merged = true }.Observe());
        foreach (string fault in new[] { "parents", "tree", "app", "suite", "checked-sha", "url", "fork", "pull",
            "head", "actor", "workflow-path", "run-path", "blob", "ambiguous", "truncated" })
            Assert.Reject<InvalidDataException>(() => new Server { Fault = fault }.Observe());

        var automatic = new Server("push");
        var inputs = Enumerable.Range(0, 16).ToDictionary(i => $"input{i}", _ => new string('a', 4096));
        Assert.Reject<InvalidDataException>(() => new HostedWorkflow(5, Workflow, Blob, 42,
            "workflow_dispatch", "push", inputs, []).Validate());
        Assert.Reject<InvalidDataException>(() => new Server("push") { Attempt = 2 }.Observe());
        var pushed = automatic.Observe();
        Assert.That(pushed.Length == 2 && pushed.All(c => c.Hosted?.CheckedSha == SourceSha), "Push must check the source.");
        automatic.Fault = "replace";
        Assert.Reject<InvalidDataException>(() => automatic.Observe());

        var delayed = new Server("workflow_dispatch") { FirstFailed = true, LatestOmitsA = true };
        var initial = delayed.Observe();
        Assert.That(delayed.Observe(1, initial).Length == 0, "Retry must first wait for its own run attempt.");
        delayed.Attempt = 2;
        var afterSiblingRetry = delayed.Observe(2, []);
        Assert.That(afterSiblingRetry.Length == 2 && afterSiblingRetry.All(j => j.State == "success") &&
            delayed.Retries == 1, "Sibling retries must preserve an earlier successful job.");

        var dispatch = new Server("workflow_dispatch");
        var reused = new Server("workflow_dispatch") { Fault = "reuse" };
        Assert.That(reused.Observe().Length == 2, "Unchanged source dispatch.");
        reused.Integrated = true;
        Assert.Reject<InvalidDataException>(() => reused.Observe());
        Assert.Reject<InvalidDataException>(() => reused.Observe());
        Assert.That(reused.Dispatches == 2, "Never repeat a dispatch after a mismatched receipt.");
        var candidate = dispatch.Observe();
        Assert.That(candidate.Length == 2 && candidate.SequenceEqual(dispatch.Observe()) && dispatch.Dispatches == 1,
            "Resuming must reuse the acknowledged dispatch.");
        dispatch.Integrated = true;
        var integrated = dispatch.Observe();
        Assert.That(integrated.Length == 2 && integrated.All(c => c.Head == Merge && c.Run == "72") &&
            integrated.SequenceEqual(dispatch.Observe()) && dispatch.Dispatches == 2,
            "Integrated CI needs one independent run on the actual merge.");
        foreach (string fault in new[] { "lost-dispatch", "empty-dispatch" })
        {
            var lost = new Server("workflow_dispatch") { Fault = fault };
            Assert.Reject<Uncertain>(() => lost.Observe());
            lost.Fault = "";
            Assert.Reject<Uncertain>(() => lost.Observe());
            Assert.That(lost.Dispatches == 1, "No replay after an unacknowledged dispatch.");
        }

        var unauthorized = new Server { FirstFailed = true };
        var failed = unauthorized.Observe();
        unauthorized.Attempt = 2;
        Assert.Reject<InvalidDataException>(() => unauthorized.Observe(0, failed));
        foreach (bool loseReply in new[] { false, true })
        {
            var retry = new Server { FirstFailed = true, LatestOmitsA = loseReply };
            var first = retry.Observe();
            var retained = first.Single(c => c.Name == "A");
            Assert.That(retained.Hosted?.JobState == "success" && first.Single(c => c.Name == "B").State == "failure",
                "Retain the successful sibling separately from the failed workflow.");
            if (loseReply)
            {
                retry.Fault = "lost-retry";
                Assert.Reject<Uncertain>(() => retry.Observe(1, first));
                retry.Fault = "";
            }
            else Assert.That(retry.Observe(1, first).Length == 0, "Wait for the new attempt.");
            Assert.That(retry.Observe(1, first).Length == 0 && retry.Retries == 1,
                "The old attempt cannot satisfy a retry or trigger another POST.");
            retry.Attempt = 2;
            var next = retry.Observe(1, first);
            Assert.That(next.Length == 2 && next.All(c => c.State == "success" && c.Run == "71" && c.Hosted?.RunAttempt == 2)
                && next.Single(c => c.Name == "A") is { Attempt: 1, Hosted: { JobId: 101, CheckId: 201 } }
                && next.Single(c => c.Name == "B") is { Attempt: 2, Hosted: { JobId: 103, CheckId: 203 } }
                && (!loseReply || retry.HistoryReads > 0), "Only B should be re-executed, preserving A's original evidence.");
            Assert.That(next.SequenceEqual(retry.Observe(1, next)) && retry.Retries == 1, "Retry readback changed.");
            retry.Fault = "trigger";
            Assert.Reject<InvalidDataException>(() => retry.Observe(1, next));
        }
    }
}
