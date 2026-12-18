using System.Text.Json;
using Vaw.Deployment;

namespace HostedTests;

internal static class HandoffTests
{
    static readonly string Basis = new('a', 40), Head = new('b', 40), Result = new('c', 40), Tree = new('d', 40);
    const string Dispatch = "workflow_dispatch", Build = ".github/workflows/build.yml",
        Test = ".github/workflows/test.yml", Automatic = ".github/workflows/automatic.yml", Topic = "deploy/trial";
    static readonly HostedRepository Producer = new(11, "example", "producer"), Consumer = new(12, "example", "consumer");
    static readonly WorkflowHandoff Mapping = new("up", Build, "package",
        new("example-bundle", "bundle.zip", "manifest.json", "release.json", "profile.json"),
        new("repo", "run", "bundle", "archive", "catalog", "receipt"));

    static HostedWorkflow Up() => new(51, Build, new('e', 40), 42, Dispatch, Dispatch,
        new() { ["publish"] = "false" }, new() { ["publish"] = "false" });
    static HostedWorkflow Down() => new HostedWorkflow(52, Test, new('f', 40), 43, Dispatch, Dispatch,
        new() { ["mode"] = "candidate" }, new() { ["mode"] = "integrated" }) { Handoff = Mapping };
    static Target Target(bool up) => new(up ? "up" : "down", up ? "producer" : "consumer", "main",
        (up ? Producer : Consumer).FullName, "main", "merge", up ? "tool" : "app", up ? [] : ["up"],
        [up ? new("package", "42", Build) : new("validate", "43", Test)], ["x64"], ["Release"], ["test"]);

    // The fake service survives an observer restart. The workflow artifact is a
    // real nested ZIP, and the receipt must exist before the service sees a POST.
    sealed class Server : IGitHubApi
    {
        readonly Store files = new(Assert.Scratch("handoff"));
        readonly Policy policy;
        readonly Request request;
        readonly GitPlan plan;
        public readonly GitHubBinding Binding;
        public bool Integrated;
        public int Consumes, Produces;
        public string Fault = "";
        public string AutomaticState = "success";
        public readonly ArtifactTests.Server Candidate, Final;
        ArtifactTests.Server Artifacts => Integrated ? Final : Candidate;
        string Sha => Integrated ? plan.IntegratedSha : plan.SourceSha;
        string Branch => Integrated || plan.SourceSha == plan.BaseSha ? "main" : Topic;
        int Run(bool up) => (up ? 100 : 200) + (Integrated ? 2 : 1);
        public string ActionRoot => files.Resolve("Recovery/deployment/actions");

        public Server(bool unchanged = false, HostedWorkflow? producer = null, HostedWorkflow? consumer = null,
            Target? target = null, bool? producerFirst = null, bool retainedProducer = false)
        {
            var prefix = unchanged ? Basis : Head;
            plan = new("main", Topic, "merge", "trial", Basis, prefix, [], [], unchanged ? Basis : Result, Tree);
            Candidate = new(Producer, 101, prefix, "1.2.3", Branch);
            Final = new(Producer, 102, plan.IntegratedSha, "1.2.3", "main") { ArtifactId = 8 };
            var upstream = Target(true);
            if (retainedProducer)
                upstream = upstream with { RetainRelease = new("15", "v1.2.3", "1.2.3", Head) };
            HostedWorkflow[] workflows = [producer ?? Up()];
            if (producerFirst is bool first)
            {
                var automatic = new HostedWorkflow(53, Automatic, Tree, 42, "push", "push", [], []);
                workflows = first ? [workflows[0], automatic] : [automatic, workflows[0]];
                upstream = upstream with { Checks = [.. upstream.Checks,
                    new("compile", "42", Automatic), new("unit", "42", Automatic)] };
            }
            var config = new GitHubBinding("deployment/github/1", "demo", "client", 91, 23,
                [new("up", Producer, workflows, null, []),
                 new("down", Consumer, [consumer ?? Down()], null, [])]);
            files.Put(GitHubBinding.RecipePath, config);
            policy = new("deployment/1", "demo", "workspace", 1, [upstream, target ?? Target(false)],
                [new("client", ["up", "down"])], [new(GitHubBinding.RecipePath, Wire.Hash(config))],
                2, 60, Admission.RequiredEffects, ["up", "down"]);
            request = new("trial", 1, Wire.Hash(policy), 1, new('a', 64),
                policy.Members.Select(m => new Source(m.Id, prefix, Basis, "1.2.3", Topic)).ToArray());
            Admission.Validate(policy, request, files);
            Binding = GitHubBinding.Load(files, policy);
        }

        public CheckRun[] Observe(bool up, CheckRun[]? completed = null, bool legacy = false, int retry = 0)
        {
            var target = policy.Members[up ? 0 : 1];
            var service = new GitHubActions(this, Binding.Members.Single(m => m.Member == target.Id),
                Binding.ActorId, files, request);
            Dictionary<string, CheckRun[]> green = [];
            if (completed != null) green.Add("up", completed);
            return service.Observe(target, plan, Integrated, null, retry, null, default,
                legacy ? null : new(policy, Binding, green));
        }

        JsonElement? AutomaticResponse(string path)
        {
            int id = Integrated ? 302 : 301;
            const string page = "&per_page=100&page=1";
            JsonElement Json(object value) => JsonSerializer.SerializeToElement(value);
            var run = new
            {
                id, workflow_id = 53, path = Automatic, @event = "push", head_sha = Sha, head_branch = Branch,
                repository = new { id = Producer.Id }, head_repository = new { id = Producer.Id },
                actor = new { id = 23 }, run_attempt = 1, check_suite_id = 91,
                status = AutomaticState == "queued" ? "in_progress" : "completed",
                conclusion = AutomaticState == "failure" ? "failure" : "success"
            };
            if (path == "actions/workflows/53") return Json(new { id = 53, path = Automatic, state = "active" });
            if (path == $"contents/{Automatic}?ref={Sha}") return Json(new { sha = Tree });
            if (path == $"actions/workflows/53/runs?head_sha={Sha}&event=push" + page)
                return Json(new { total_count = 1, workflow_runs = new[] { run } });
            if (path == $"actions/runs/{id}") return Json(run);
            var jobs = new[] { "compile", "unit" }.Take(AutomaticState == "missing" ? 1 : 2)
                .Select((name, i) => new
                {
                    id = id * 10 + i, name, run_id = id, run_attempt = 1, head_sha = Sha,
                    status = i == 1 && AutomaticState == "queued" ? "queued" : "completed",
                    conclusion = i == 1 && AutomaticState == "failure" ? "failure" : "success",
                    check_run_url = $"https://api.github.com/repos/{Producer.FullName}/check-runs/{id * 10 + i}"
                }).ToArray();
            if (path == $"actions/runs/{id}/jobs?filter=latest" + page)
                return Json(new { total_count = jobs.Length, jobs });
            foreach (var job in jobs)
                if (path == $"check-runs/{job.id}") return Json(new
                {
                    job.id, job.name, app = new { id = 42 }, head_sha = Sha, check_suite = new { id = 91 },
                    job.status, job.conclusion
                });
            return null;
        }

        public JsonElement Send(HostedRepository repository, HttpMethod method, string path, object? body = null,
            CancellationToken cancellationToken = default, bool allowMissing = false)
        {
            bool up = repository == Producer;
            if (!up && repository != Consumer) throw new Exception("Unexpected repository.");
            var workflows = Binding.Members[up ? 0 : 1].Workflows;
            if (workflows.Length > 1 && method == HttpMethod.Get && AutomaticResponse(path) is { } reply) return reply;
            var wf = workflows.Single(w => w.Path != Automatic);
            int run = Run(up);
            string name = up ? "package" : "validate";
            JsonElement Json(object value) => JsonSerializer.SerializeToElement(value);
            if (method == HttpMethod.Post && path == $"actions/workflows/{wf.Id}/dispatches")
            {
                var payload = Json(body!);
                var inputs = payload.GetProperty("inputs");
                Assert.That(payload.GetProperty("ref").GetString() == Branch, "Dispatch branch must match the phase.");
                if (up)
                {
                    Produces++;
                    Assert.That(inputs.GetProperty("publish").GetString() == "false", "Lost the static producer input.");
                }
                else
                {
                    Consumes++;
                    var proof = Directory.GetFiles(ActionRoot, "*.inputs.json")
                        .Select(f => Wire.Parse<JsonElement>(File.ReadAllBytes(f)))
                        .Single(j => j.GetProperty("integrated").GetBoolean() == Integrated);
                    var artifact = proof.GetProperty("artifact");
                    var receipt = files.Read<JsonElement>("Recovery/deployment/actions/" + proof.GetProperty("key").GetString() + ".json");
                    Assert.That(receipt.GetProperty("run").ValueKind == JsonValueKind.Null &&
                        Wire.Digest(receipt.GetProperty("handoffSha256").GetString()!) &&
                        proof.GetProperty("requestHash").GetString() == Wire.Hash(request) &&
                        JsonElement.DeepEquals(inputs, proof.GetProperty("inputs")), "Missing sealed pre-dispatch inputs.");
                    Assert.That(inputs.EnumerateObject().Count() == 7 &&
                        inputs.GetProperty("mode").GetString() == (Integrated ? "integrated" : "candidate") &&
                        inputs.GetProperty("repo").GetString() == Producer.FullName &&
                        inputs.GetProperty("run").GetString() == (Integrated ? "102" : "101") &&
                        inputs.GetProperty("bundle").GetString() == Mapping.Artifact.Name &&
                        new[] { "archive", "catalog", "receipt" }.All(key => Wire.Digest(inputs.GetProperty(key).GetString()!) &&
                            inputs.GetProperty(key).GetString() == artifact.GetProperty(key + "Sha256").GetString()),
                        "Incomplete or stale dependent dispatch.");
                    if (Fault == "lost") throw new Uncertain("Lost response");
                }
                return Json(new { workflow_run_id = run });
            }
            if (method != HttpMethod.Get) throw new Exception("Unexpected mutation.");
            if (path == "git/ref/heads/" + Branch) return Json(new { @ref = "refs/heads/" + Branch,
                @object = new { type = "commit", sha = Fault == "branch" && !up ? Tree : Sha } });
            if (path == $"actions/workflows/{wf.Id}") return Json(new { id = wf.Id, path = wf.Path, state = "active" });
            if (path == $"contents/{wf.Path}?ref={Sha}") return Json(new { sha = up && Fault == "revision" ? Tree : wf.Blob });
            if (path == "git/commits/" + Sha) return Json(new { sha = Sha, tree = new { sha = Tree } });
            if (path == $"actions/runs/{run}") return Json(new
            {
                id = run, workflow_id = wf.Id, path = wf.Path, @event = Dispatch, head_sha = Sha, head_branch = Branch,
                repository = new { id = repository.Id }, head_repository = new { id = repository.Id },
                actor = new { id = up && Fault == "actor" ? 99 : 23 }, run_attempt = up && Fault == "attempt" ? 2 : 1,
                triggering_actor = new { id = 23 }, run_started_at = "2026-02-01T00:00:00Z",
                check_suite_id = 90, status = "completed", conclusion = "success"
            });
            if (path == $"actions/runs/{run}/jobs?filter=latest&per_page=100&page=1")
                return Json(new { total_count = 1, jobs = new[] { new { id = run + 20, name, run_id = run,
                    run_attempt = 1, head_sha = Sha, status = "completed", conclusion = "success",
                    check_run_url = $"https://api.github.com/repos/{repository.FullName}/check-runs/{run + 10}" } } });
            if (path == $"check-runs/{run + 10}") return Json(new
            {
                id = run + 10, name, app = new { id = up && Fault == "publisher" ? 400 : wf.PublisherId },
                head_sha = Sha, check_suite = new { id = 90 }, status = "completed", conclusion = "success"
            });
            return Artifacts.Send(repository, method, path, body, cancellationToken, allowMissing);
        }

        public byte[] DownloadArtifact(HostedRepository repository, long artifactId, long expectedLength,
            CancellationToken cancellationToken = default)
        {
            var archive = Artifacts.DownloadArtifact(repository, artifactId, expectedLength, cancellationToken);
            if (Fault == "rerun-during-download") Fault = "attempt";
            if (Fault == "replace-during-download") Artifacts.ArtifactId++;
            return archive;
        }

        public JsonElement Upload(HostedRepository repository, long releaseId, string name, Stream content,
            CancellationToken cancellationToken = default) => throw new Exception("Unexpected upload.");
    }

    public static void Run()
    {
        var wf = Up();
        Assert.That(Wire.Hash(wf) == Wire.Hash(new { wf.Id, wf.Path, wf.Blob, wf.PublisherId,
            wf.CandidateEvent, wf.IntegratedEvent, wf.CandidateInputs, wf.IntegratedInputs }),
            "An absent handoff must preserve existing recipe bytes.");
        Assert.Reject<InvalidDataException>(() => new Server(target: Target(false) with { DependsOn = [] }));
        var retained = Assert.Reject<InvalidDataException>(() => new Server(unchanged: true, retainedProducer: true));
        Assert.That(retained.Message.Contains("retained release", StringComparison.Ordinal),
            "CI on a retained producer's newer base cannot supply the sealed release bytes.");
        Assert.Reject<InvalidDataException>(() => new Server(producer: Up() with { IntegratedEvent = "push", IntegratedInputs = [] }));
        Assert.Reject<InvalidDataException>(() => new Server(consumer: Down() with { CandidateEvent = "push", CandidateInputs = [] }));
        foreach (var invalid in new[] { Mapping with { Check = "unknown" }, Mapping with { Workflow = Test },
            Mapping with { Member = "down" }, Mapping with { Inputs = Mapping.Inputs with { Run = "Repo" } },
            Mapping with { Inputs = Mapping.Inputs with { CatalogSha256 = "BAD KEY" } } })
            Assert.Reject<InvalidDataException>(() => new Server(consumer: Down() with { Handoff = invalid }));
        Assert.Reject<InvalidDataException>(() => new Server(consumer: Down() with { IntegratedInputs = new() { ["RUN"] = "123" } }));
        Assert.Reject<InvalidDataException>(() => new Server(consumer: Down() with
            { CandidateInputs = Enumerable.Range(0, 20).ToDictionary(i => $"key{i}", _ => "v") }));

        var missing = new Server { Integrated = true };
        Assert.Reject<Uncertain>(() => missing.Observe(true));
        Assert.That(missing.Produces == 0, "An absent candidate receipt must block the integrated POST.");
        var replaced = new Server { Fault = "replace-during-download" };
        var upstream = replaced.Observe(true);
        Assert.Reject<InvalidDataException>(() => replaced.Observe(false, upstream));
        Assert.That(replaced.Candidate.Downloads == 1 && replaced.Consumes == 0 &&
            !Directory.EnumerateFiles(replaced.ActionRoot, "*.inputs.json").Any(),
            "An artifact replacement during transfer must block even the first consumer intent.");
        foreach (bool first in new[] { true, false })
        {
            var ordered = new Server(producerFirst: first);
            foreach (bool integrated in new[] { false, true })
            {
                ordered.Integrated = integrated;
                int before = ordered.Produces;
                foreach (var state in new[] { "missing", "queued", "failure" })
                {
                    ordered.AutomaticState = state;
                    var blocked = ordered.Observe(true);
                    Assert.That(ordered.Produces == before && blocked.Any(r => r.Name == "compile") &&
                        blocked.All(r => r.Workflow != Build) &&
                        (state == "missing" ? blocked.Length == 1 : blocked.Single(r => r.Name == "unit").State == state),
                        "The producer must wait for every automatic job in the same phase, in either binding order.");
                }
                ordered.AutomaticState = "success";
                var ready = ordered.Observe(true);
                Assert.That(ready.Length == 3 && ready.All(r => r.State == "success") &&
                    ready.SequenceEqual(ordered.Observe(true)) && ordered.Produces == before + 1,
                    "A green automatic workflow must release exactly one producer dispatch for this phase.");
            }
        }
        foreach (bool unchanged in new[] { false, true })
        {
            var service = new Server(unchanged);
            var first = service.Observe(true);
            var candidate = service.Observe(false, first);
            Assert.That(candidate.Single().State == "success" && candidate.SequenceEqual(service.Observe(false, first)) &&
                service.Candidate.Downloads == 1, "A resumed gate must recheck metadata without a second download.");
            service.Integrated = true;
            var final = service.Observe(true);
            Assert.Reject<InvalidDataException>(() => service.Observe(false, first));
            service.Final.ArtifactId = service.Candidate.ArtifactId;
            Assert.Reject<InvalidDataException>(() => service.Observe(false, final));
            service.Final.ArtifactId++;
            var after = service.Observe(false, final);
            Assert.That(after.Single().Run == "202" && after.SequenceEqual(service.Observe(false, final)) &&
                service.Produces == 2 && service.Consumes == 2, "Both phases require distinct trusted producer and consumer runs.");
        }

        var server = new Server();
        var rows = server.Observe(true);
        var good = rows.Single();
        var hosted = good.Hosted!;
        Assert.Reject<InvalidDataException>(() => server.Observe(false, rows, legacy: true));
        Assert.Reject<InvalidDataException>(() => server.Observe(false));
        foreach (var bad in new[] { good with { Head = Tree }, good with { Base = Head }, good with { Run = "100" },
            good with { State = "failure" }, good with { Attempt = 2 }, good with { Hosted = null },
            good with { Hosted = hosted with { JobId = 2 } }, good with { Hosted = hosted with { RepositoryId = 12 } },
            good with { Hosted = hosted with { RunAttempt = 2 } }, good with { Hosted = hosted with { Tree = Basis } } })
            Assert.Reject<InvalidDataException>(() => server.Observe(false, [bad]));
        foreach (var fault in new[] { "actor", "revision", "publisher", "attempt", "branch", "rerun-during-download" })
        {
            server.Fault = fault;
            Assert.Reject<InvalidDataException>(() => server.Observe(false, rows));
        }
        Assert.That(server.Consumes == 0, "A rejected dependency must never dispatch a consumer.");
        server.Fault = "";
        server.Observe(false, rows);
        server.Candidate.ArtifactId++;
        Assert.Reject<InvalidDataException>(() => server.Observe(false, rows));
        server.Candidate.ArtifactId--;
        server.Binding.Members[1].Workflows[0].CandidateInputs["mode"] = "different";
        Assert.Reject<InvalidDataException>(() => server.Observe(false, rows));
        server.Binding.Members[1].Workflows[0].CandidateInputs["mode"] = "candidate";
        var proof = Directory.GetFiles(server.ActionRoot, "*.inputs.json").Single();
        File.WriteAllText(proof, File.ReadAllText(proof).Replace("example-bundle", "unexpected-bundle"));
        Assert.Reject<InvalidDataException>(() => server.Observe(false, rows));
        Assert.That(server.Consumes == 1, "Neither a modified receipt nor producer drift can redispatch.");

        var lost = new Server { Fault = "lost" };
        var green = lost.Observe(true);
        Assert.Reject<Uncertain>(() => lost.Observe(false, green));
        lost.Fault = "";
        Assert.Reject<Uncertain>(() => lost.Observe(false, green));
        Assert.That(lost.Consumes == 1, "Do not replay an unacknowledged dependent dispatch.");
    }
}
