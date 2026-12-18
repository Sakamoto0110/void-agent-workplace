using System.Security.Cryptography;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using Vaw.Deployment;

namespace HostedTests;

internal static class RepositoryTests
{
    static readonly HostedRepository Repo = new(31, "owner", "project");
    static readonly string Original = new('1', 40), SourceSha = new('2', 40), Middle = new('3', 40),
        Integrated = new('4', 40), Rebased = new('5', 40), Undo = new('6', 40), Restored = new('7', 40),
        PriorTree = new('a', 40), CandidateTree = new('b', 40), MiddleTree = new('c', 40);
    const string Branch = "delivery/release";

    static string Line(string text) => $"{text.Length + 4:x4}{text}";
    static byte[] Bytes(string text) => Encoding.ASCII.GetBytes(text);
    static JsonElement Json(object data) => JsonSerializer.SerializeToElement(data);

    sealed class Source : IGitHubSource
    {
        public string Resolve(string branch) => SourceSha;
        public string Tree(string sha) => sha == Original ? PriorTree : sha == Middle ? MiddleTree : CandidateTree;
        public string[] Commits(string baseSha, string sourceSha, bool linear) => [Middle, SourceSha];
        public byte[] Pack(string baseSha, string sourceSha)
        {
            var header = Bytes("PACK\x00\x00\x00\x02\x00\x00\x00\x00");
            return [.. header, .. SHA1.HashData(header)];
        }
    }

    sealed class Hub : IGitHubApi
    {
        public string Tip = Original;
        public bool? Protected = true;
        public bool WrongActor, WrongTree, WrongParent, Blocked, WrongIdentity, RemoveTopics, DriftOnRead, DriftAtPullLookup;
        public string Drop = "";
        public int Pushes, Merges, Pulls, Closes;
        public int Advertisements, CommitReads;
        public string? Report, TopicName;
        public Action<Hub>? AfterCreate;
        public Dictionary<string, string> Topics = new();
        readonly Dictionary<string, (long Id, string Stamp)> requests = new();
        readonly Dictionary<string, string> merged = new();
        readonly Dictionary<string, JsonElement> commits = new()
        {
            [Original] = Commit(Original, PriorTree, []), [SourceSha] = Commit(SourceSha, CandidateTree, [Middle])
        };

        static JsonElement Commit(string sha, string tree, string[] parents, string message = "") =>
            Json(new { sha, message, tree = new { sha = tree }, parents = parents.Select(x => new { sha = x }) });

        void Lost(string stage)
        {
            if (Drop != stage) return;
            Drop = "";
            throw new Uncertain("Injected lost response");
        }

        public byte[] AdvertiseRefs(HostedRepository repository, CancellationToken cancellationToken = default)
        {
            Advertisements++;
            return Bytes(Line("# service=git-receive-pack\n") + "0000" +
                Line(Tip + " refs/heads/main\0report-status object-format=sha1\n") +
                string.Concat(Topics.Select(t => Line($"{t.Value} refs/heads/{t.Key}\n"))) + "0000");
        }

        public byte[] ReceivePack(HostedRepository repository, byte[] request, CancellationToken cancellationToken = default)
        {
            string command = Line(new string('0', 40) + " " + SourceSha + " refs/heads/" + Branch + "\0report-status\n");
            Assert.That(repository == Repo && request.AsSpan().StartsWith(Bytes(command + "0000PACK")),
                "Expected exactly one create-only update");
            Topics.Add(Branch, SourceSha);
            Pushes++;
            Lost("push");
            AfterCreate?.Invoke(this);
            return Bytes(Report ?? Line("unpack ok\n") + Line("ok refs/heads/" + Branch + "\n") + "0000");
        }

        public void ChangeSourceTree() => commits[SourceSha] = Commit(SourceSha, MiddleTree, [Middle]);
        public void AddUnexpectedPull() => requests.Add(Branch, (1, "another operation"));

        public JsonElement Upload(HostedRepository repository, long releaseId, string name, Stream content,
            CancellationToken cancellationToken = default) => throw new NotSupportedException();

        public JsonElement Send(HostedRepository repository, HttpMethod method, string path, object? body = null,
            CancellationToken cancellationToken = default, bool allowMissing = false)
        {
            if (repository != Repo) throw new InvalidDataException("Wrong test repository.");
            var repo = new { id = Repo.Id, full_name = Repo.FullName };
            if (method == HttpMethod.Get)
            {
                if (path == "") return Json(new { id = WrongIdentity ? 32 : 31, full_name = Repo.FullName,
                    archived = false, disabled = false, delete_branch_on_merge = RemoveTopics,
                    allow_merge_commit = true, allow_squash_merge = true, allow_rebase_merge = true });
                if (path == "branches/main") return Json(new { name = "main", @protected = Protected, commit = new { sha = Tip } });
                if (path.StartsWith("git/ref/heads/") && allowMissing)
                {
                    string branch = path["git/ref/heads/".Length..];
                    return Topics.TryGetValue(branch, out var sha)
                        ? Json(new { @ref = "refs/heads/" + (TopicName ?? branch), @object = new { type = "commit", sha } }) : default;
                }
                if (path.StartsWith("git/commits/"))
                {
                    CommitReads++;
                    if (DriftOnRead) Tip = new('f', 40);
                    return commits[path["git/commits/".Length..]];
                }
                if (path.StartsWith("pulls?state=all&head="))
                {
                    if (DriftAtPullLookup) Tip = Middle;
                    return Json(requests.Where(x => path.Contains("head=" + Uri.EscapeDataString("owner:" + x.Key) + "&base=main&"))
                        .Select(x => new { number = x.Value.Id }));
                }
                if (path.StartsWith("pulls/"))
                {
                    var (topic, pr) = requests.Single(x => path == "pulls/" + x.Value.Id);
                    bool done = merged.TryGetValue(topic, out string? result);
                    return Json(new
                    {
                        number = pr.Id, body = pr.Stamp, user = new { id = WrongActor ? 52 : 51 },
                        head = new { @ref = topic, sha = Topics[topic], repo }, draft = false,
                        @base = new { @ref = "main", sha = Tip, repo }, auto_merge = (string?)null,
                        state = done || Closes > 0 ? "closed" : "open", merged = done, merged_by = new { id = 51 },
                        mergeable = !Blocked, mergeable_state = Blocked ? "blocked" : "clean",
                        merge_commit_sha = done ? result : Middle
                    });
                }
            }
            var input = Json(body!);
            string Read(string field) => input.GetProperty(field).GetString()!;
            if (method == HttpMethod.Post && path == "pulls")
            {
                requests.Add(Read("head"), (++Pulls, Read("body")));
                Lost("pull");
                return Json(new { number = Pulls });
            }
            if (method == HttpMethod.Patch && path == "pulls/1")
            {
                Assert.That(Read("state") == "closed", "Unexpected PR edit");
                Closes++;
                Lost("close");
                return default;
            }
            if (method == HttpMethod.Put && path.StartsWith("pulls/"))
            {
                string topic = requests.Single(x => path == $"pulls/{x.Value.Id}/merge").Key;
                string target = topic == Branch ? Integrated : Restored;
                Assert.That(Read("sha") == Topics[topic], "Missing PR SHA guard");
                string tree = WrongTree ? MiddleTree : topic == Branch ? CandidateTree : PriorTree;
                string parent = WrongParent ? Middle : Tip;
                if (Read("merge_method") == "rebase" && topic == Branch)
                {
                    commits[Rebased] = Commit(Rebased, MiddleTree, [parent]);
                    parent = Rebased;
                }
                commits[target] = Commit(target, tree, Read("merge_method") == "merge" ? [parent, Topics[topic]] : [parent]);
                Tip = target;
                Merges++;
                merged.Add(topic, target);
                Lost(topic == Branch ? "merge" : "recover");
                return Json(new { merged = true, sha = target });
            }
            if (method == HttpMethod.Post && path == "git/commits")
            {
                Assert.That(Read("tree") == PriorTree && input.GetProperty("parents")[0].GetString() == Integrated,
                    "Compensation must be a new commit on top of the integration");
                commits[Undo] = Commit(Undo, PriorTree, [Integrated], Read("message"));
                return commits[Undo];
            }
            if (method == HttpMethod.Post && path == "git/refs")
            {
                Assert.That(Read("ref").StartsWith("refs/heads/vaw-recover/"), "Recovery requires a fresh ref");
                Topics.Add(Read("ref")["refs/heads/".Length..], Read("sha"));
                return default;
            }
            throw new Exception("Unexpected GitHub operation " + path);
        }
    }

    // Exercise trusted local Git plumbing without importing any owner repository.
    // Materialize the tiny object database directly, including two synthetic commits.
    static void VerifySource()
    {
        var root = Assert.Scratch("local-source");
        var git = Directory.CreateDirectory(Path.Combine(root, ".git")).FullName;
        var refs = Directory.CreateDirectory(Path.Combine(git, "refs", "heads")).FullName;
        File.WriteAllText(Path.Combine(git, "HEAD"), "ref: refs/heads/main\n");
        File.WriteAllText(Path.Combine(git, "config"), "[core]\n\tbare = false\n");
        string Put(string type, byte[] data)
        {
            byte[] bytes = [.. Bytes(type + " " + data.Length + "\0"), .. data];
            string sha = Convert.ToHexStringLower(SHA1.HashData(bytes));
            var dir = Directory.CreateDirectory(Path.Combine(git, "objects", sha[..2]));
            using var file = new FileStream(Path.Combine(dir.FullName, sha[2..]), FileMode.CreateNew);
            using var z = new ZLibStream(file, CompressionLevel.Fastest);
            z.Write(bytes);
            return sha;
        }
        const string identity = "Fixture <fixture@example.invalid> 1718316000 +0000\n";
        const string tail = "author " + identity + "committer " + identity + "\ndelivery\n";
        var initial = Put("commit", Bytes($"tree {Put("tree", [])}\n" + tail));
        var blob = Put("blob", Bytes("test data"));
        var tree = Put("tree", [.. Bytes("100644 fixture\0"), .. Convert.FromHexString(blob)]);
        var candidate = Put("commit", Bytes($"tree {tree}\nparent {initial}\n" + tail));
        File.WriteAllText(Path.Combine(refs, "main"), candidate + "\n");
        var source = new LocalGitHubSource(root);
        var ciTree = Put("tree", [.. Bytes("100644 ci.yml\0"), .. Convert.FromHexString(blob)]);
        var github = Put("tree", [.. Bytes("40000 workflows\0"), .. Convert.FromHexString(ciTree)]);
        var withWorkflows = Put("tree", [.. Bytes("40000 .github\0"), .. Convert.FromHexString(github)]);
        var workflowCommit = Put("commit", Bytes($"tree {withWorkflows}\nparent {candidate}\n" + tail));
        var recipe = new HostedWorkflow(1, ".github/workflows/ci.yml", blob, 2, "push", "push", [], []);
        source.CheckWorkflows(workflowCommit, workflowCommit, [recipe]);
        Assert.Reject<InvalidDataException>(() => source.CheckWorkflows(initial, workflowCommit, []));
        Assert.Reject<InvalidDataException>(() => source.CheckWorkflows(workflowCommit, workflowCommit,
            [recipe with { Blob = candidate }]));
        Assert.That(source.Resolve("main") == candidate && source.Tree(candidate) == tree &&
            source.Commits(initial, candidate, true).SequenceEqual([candidate]), "Local Git source mismatch");
        var pack = source.Pack(initial, candidate);
        Assert.That(pack.AsSpan().StartsWith("PACK"u8) &&
            SHA1.HashData(pack.AsSpan(0, pack.Length - 20)).AsSpan().SequenceEqual(pack.AsSpan(pack.Length - 20)),
            "Corrupt pack from local Git");
        Assert.Reject<InvalidDataException>(() => source.Commits(candidate, initial, false));
    }

    static void VerifyUnprotectedBaseApproval()
    {
        const string operation = "scope/delivery-1/project";
        var approval = new UnprotectedBaseApproval(Repo, "main", Original, SourceSha, operation);
        var hub = new Hub { Protected = false };
        GitHubRepository Open(UnprotectedBaseApproval? permit) => new(hub, Repo, new Source(), 51, permit);
        GitPlan Plan(UnprotectedBaseApproval? permit) =>
            Open(permit).Prepare("main", Branch, SourceSha, "merge", operation);

        foreach (var wrong in new[]
        {
            approval with { Repository = Repo with { Id = 32 } },
            approval with { Repository = Repo with { Owner = "someone" } },
            approval with { Repository = Repo with { Name = "other" } },
            approval with { BaseBranch = "Main" },
            approval with { BaseSha = Middle },
            approval with { SourceSha = Middle },
            approval with { OperationId = "scope/delivery-2/project" },
            approval with { SourceSha = SourceSha[..12] }
        })
            Assert.Reject<InvalidDataException>(() => Plan(wrong));

        hub.Protected = null;
        Assert.Reject<InvalidDataException>(() => Plan(approval));
        hub.Protected = false;
        hub.WrongIdentity = true;
        Assert.Reject<InvalidDataException>(() => Plan(approval));
        hub.WrongIdentity = false;
        hub.RemoveTopics = true;
        Assert.Reject<InvalidDataException>(() => Plan(approval));
        hub.RemoveTopics = false;
        var plan = Plan(approval);

        hub.Tip = Middle;
        Assert.Reject<InvalidDataException>(() => Plan(approval));
        Assert.Reject<InvalidDataException>(() => Open(approval).Push(plan));
        hub.Tip = Original;
        Assert.Reject<InvalidDataException>(() => Open(approval).Push(plan with { SourceSha = Middle }));
        Assert.Reject<InvalidDataException>(() => Open(approval).Push(plan with { OperationId = "different" }));
        Assert.Reject<InvalidDataException>(() => Open(null).Push(plan));
        Assert.That(hub.Pushes == 0, "Unapproved source or drift reached the network write.");

        Open(approval).Push(plan);
        hub.DriftAtPullLookup = true;
        Assert.Reject<InvalidDataException>(() => Open(approval).EnsurePull(plan));
        Assert.That(hub.Pulls == 0, "Created a PR after its base moved during lookup.");
        hub.DriftAtPullLookup = false;
        hub.Tip = Original;
        Open(approval).EnsurePull(plan);
        hub.Tip = Middle;
        Assert.Reject<InvalidDataException>(() => Open(approval).Integrate(plan));
        hub.Tip = Original;
        Assert.Reject<InvalidDataException>(() => Open(null).Integrate(plan));
        hub.Blocked = true;
        Assert.Reject<Waiting>(() => Open(approval).Integrate(plan));
        Assert.That(hub.Merges == 0, "A local exception bypassed a stale base or a GitHub merge gate.");
        hub.Blocked = false;
        Assert.That(Open(approval).Integrate(plan) == Integrated, "Approved merge failed.");
        var confirmed = Open(approval).ConfirmIntegration(plan, Integrated);
        Assert.Reject<InvalidDataException>(() => Open(approval).Observe(plan with { BaseSha = Middle }));
        Assert.Reject<InvalidDataException>(() => Open(null).Rollback(confirmed));
        hub.Tip = Middle;
        Assert.Reject<Uncertain>(() => Open(approval).Rollback(confirmed));
        Assert.That(hub.Pulls == 1 && hub.Merges == 1, "Approval covered an unrelated tip.");
        hub.Tip = Integrated;
        hub.Drop = "recover";
        Assert.Reject<Uncertain>(() => Open(approval).Rollback(confirmed));
        Assert.That(Open(approval).Rollback(plan) == Restored && Open(approval).VerifyRecovered(confirmed) &&
            hub.Pulls == 2 && hub.Merges == 2 && hub.Topics[Branch] == SourceSha,
            "A replay failed to verify the approved compensation.");
        hub.Tip = Middle;
        Assert.Reject<InvalidDataException>(() => Open(approval).VerifyRecovered(confirmed));
    }

    static void VerifyPushReports()
    {
        static string Push(Hub hub)
        {
            var repository = new GitHubRepository(hub, Repo, new Source(), 51);
            var plan = repository.Prepare("main", Branch, SourceSha, "merge", "scope/delivery-1/project");
            return repository.Push(plan);
        }
        var unpack = Line("unpack ok\n");
        var ok = Line("ok refs/heads/" + Branch + "\n");
        var rejected = Line("ng refs/heads/" + Branch + " private-server-message\n");
        var normal = new Hub();
        Assert.That(Push(normal) == SourceSha && normal.Pushes == 1 && normal.Advertisements == 1 &&
            normal.CommitReads == 0, "Expected the ordinary receipt path.");

        foreach (var report in new[] { "0000", unpack + "0000", unpack + ok + "00000000" })
        {
            var hub = new Hub { Report = report };
            Assert.That(Push(hub) == SourceSha && hub.Pushes == 1 && hub.Advertisements == 2 &&
                hub.CommitReads == 1 && hub.Pulls == 0, "A partial report requires independent proof and no second write.");
        }
        // The fixture creates the expected ref even for a negative or contradictory
        // report. Its presence cannot turn an explicit refusal into a success.
        foreach (var report in new[]
        {
            unpack + rejected + "0000", Line("unpack failed\n") + ok + "0000",
            unpack + Line("ok refs/heads/other\n") + "0000", unpack + ok + rejected + "0000",
            unpack + ok + ok + "0000", ok + unpack + "0000", unpack + ok,
            unpack + "0000" + rejected + "0000", Line("unpack ok\n\n") + ok + "0000",
            Line("unknown\n") + "0000", "00000000", "00000000000000000000"
        })
        {
            var hub = new Hub { Report = report };
            var error = Assert.Reject<Uncertain>(() => Push(hub));
            Assert.That(!error.Message.Contains("private-server-message") && hub.Pushes == 1 &&
                hub.CommitReads == 0 && hub.Advertisements == 1, "Unexpected report was exposed or reconciled.");
        }
        foreach (var report in new[] { "000", "000\0", "zzzz", "0002", unpack + "0000" + "0009bad", new string('0', 4097) })
        {
            var hub = new Hub { Report = report };
            Assert.Reject<InvalidDataException>(() => Push(hub));
            Assert.That(hub.Pushes == 1 && hub.CommitReads == 0, "Malformed response reached reconciliation.");
        }
        foreach (var fault in new Action<Hub>[] { h => h.Topics.Clear(), h => h.Topics[Branch] = Middle,
            h => h.ChangeSourceTree() })
        {
            var hub = new Hub { Report = unpack + "0000", AfterCreate = fault };
            Assert.Reject<Uncertain>(() => Push(hub));
            Assert.That(hub.Pushes == 1 && hub.Pulls == 0, "Unconfirmed remote triggered another write.");
        }
        foreach (var fault in new Action<Hub>[] { h => h.TopicName = "other", h => h.WrongIdentity = true,
            h => h.Protected = false, h => h.DriftAtPullLookup = true, h => h.AddUnexpectedPull(),
            h => h.Topics.Add(Branch.ToUpperInvariant(), SourceSha), h => h.Topics.Add("MAIN", Original) })
        {
            var hub = new Hub { Report = unpack + "0000", AfterCreate = fault };
            Assert.Reject<InvalidDataException>(() => Push(hub));
            Assert.That(hub.Pushes == 1 && hub.Pulls == 0, "Unsafe reconciliation after a changed GitHub observation.");
        }
    }

    public static void Run()
    {
        VerifySource();
        VerifyUnprotectedBaseApproval();
        VerifyPushReports();
        static GitHubRepository Open(Hub h) => new(h, Repo, new Source(), 51);
        static GitPlan Plan(Hub h, string strategy = "merge") =>
            Open(h).Prepare("main", Branch, SourceSha, strategy, "scope/delivery-1/project");

        foreach (string strategy in new[] { "merge", "squash", "rebase" })
        {
            var hub = new Hub();
            var plan = Plan(hub, strategy);
            Assert.That(plan.IntegratedCommits.Length == 0 && plan.TreeSha == CandidateTree, "Expected provisional plan");
            if (strategy == "merge")
            {
                hub.Drop = "push";
                Assert.Reject<Uncertain>(() => Open(hub).Push(plan));
                Assert.That(hub.Advertisements == 1 && hub.CommitReads == 0, "A lost transport response must remain uncertain.");
            }
            Assert.That(Open(hub).Push(plan) == SourceSha && hub.Pushes == 1, "Duplicate topic");
            hub.Drop = "pull";
            Assert.Reject<Uncertain>(() => Open(hub).EnsurePull(plan));
            Assert.That(Open(hub).EnsurePull(plan).State == "ready" && hub.Pulls == 1, "Duplicate PR");
            hub.Blocked = true;
            Assert.Reject<Waiting>(() => Open(hub).Integrate(plan));
            hub.Blocked = false;
            hub.WrongActor = true;
            Assert.Reject<InvalidDataException>(() => Open(hub).Integrate(plan));
            hub.WrongActor = false;
            hub.Drop = "merge";
            Assert.Reject<Uncertain>(() => Open(hub).Integrate(plan));
            var seen = Open(hub).Observe(plan);
            Assert.That(seen.Integrated && seen.BaseTip == Integrated, "Missing hosted integration");
            var actual = Open(hub).ConfirmIntegration(plan, seen.BaseTip);
            Assert.That(actual.IntegratedSha == Integrated && actual.IntegratedCommits.Length == (strategy == "rebase" ? 2 : 1),
                "Incorrect integration evidence");
            hub.Tip = new('f', 40);
            Assert.Reject<Uncertain>(() => Open(hub).Rollback(actual));
            Assert.That(hub.Pulls == 1, "Unexpected compensation of unrelated work");
            hub.Tip = Integrated;
            hub.Drop = "recover";
            Assert.Reject<Uncertain>(() => Open(hub).Rollback(actual));
            Assert.That(Open(hub).Rollback(actual) == Restored && Open(hub).VerifyRecovered(actual) &&
                hub.Pulls == 2 && hub.Merges == 2 && hub.Topics[Branch] == SourceSha, "Recovery replay produced extra effects");
        }
        Assert.Reject<InvalidDataException>(() => Plan(new Hub { Protected = false }));
        Assert.Reject<InvalidDataException>(() => Plan(new Hub { WrongIdentity = true }));
        Assert.Reject<InvalidDataException>(() => Plan(new Hub { RemoveTopics = true }));
        foreach (var hub in new[] { new Hub { WrongParent = true }, new Hub { WrongTree = true }, new Hub { DriftOnRead = true } })
        {
            var plan = Plan(hub);
            Open(hub).Push(plan);
            Open(hub).EnsurePull(plan);
            Assert.Reject<InvalidDataException>(() => Open(hub).Integrate(plan));
        }
        var lost = new Hub { Drop = "merge" };
        var provisional = Plan(lost);
        Open(lost).Push(provisional);
        Open(lost).EnsurePull(provisional);
        Assert.Reject<Uncertain>(() => Open(lost).Integrate(provisional));
        Assert.That(Open(lost).Rollback(provisional) == Restored && Open(lost).VerifyRecovered(provisional),
            "Lost merge response prevented recovery from the provisional identity");
        var clean = new Hub();
        var candidate = Plan(clean);
        Assert.Reject<InvalidDataException>(() => GitHubPacket.Create(candidate, Bytes("0000"), []));
        Assert.Reject<Uncertain>(() => GitHubPacket.Check(Branch, Bytes("0000")));
        clean.Topics.Add(Branch, Middle);
        Assert.Reject<InvalidDataException>(() => Open(clean).Push(candidate));
        var pending = new Hub();
        var unmerged = Plan(pending);
        Open(pending).Push(unmerged);
        var prior = Open(pending).EnsurePull(unmerged);
        Assert.Reject<Uncertain>(() => Open(pending).CloseUnmerged(unmerged, prior with { Number = "9" }));
        pending.WrongActor = true;
        Assert.Reject<InvalidDataException>(() => Open(pending).CloseUnmerged(unmerged, prior));
        pending.WrongActor = false;
        pending.Drop = "close";
        Assert.Reject<Uncertain>(() => Open(pending).CloseUnmerged(unmerged, prior));
        Open(pending).CloseUnmerged(unmerged, prior);
        Assert.That(pending.Closes == 1 && pending.Topics[Branch] == SourceSha && pending.Tip == Original &&
            Open(pending).InspectPull(unmerged)?.State == "closed", "Unsafe PR closure replay");
    }
}
