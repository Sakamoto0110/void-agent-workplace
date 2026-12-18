using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

// Supplied only by the trusted installation host. This is a one-attempt exception
// to the local protection prerequisite, never authority to change GitHub settings.
internal sealed record UnprotectedBaseApproval(HostedRepository Repository, string BaseBranch,
    string BaseSha, string SourceSha, string OperationId);

// Hosted merges have no predictable commit ID. Admit the reviewed source tree in
// Prepare, and replace the provisional identity only after observing the merged PR.
internal sealed class GitHubRepository : IHostedRepository
{
    readonly IGitHubApi api;
    readonly HostedRepository repository;
    readonly IGitHubSource source;
    readonly long actorId;
    readonly HostedWorkflow[] workflows = [];
    readonly UnprotectedBaseApproval? approval;

    internal GitHubRepository(IGitHubApi api, HostedRepository repository, string sourceRoot, long actorId,
        HostedWorkflow[] workflows, UnprotectedBaseApproval? approval = null)
        : this(api, repository, new LocalGitHubSource(sourceRoot), actorId, approval) => this.workflows = workflows;

    internal GitHubRepository(IGitHubApi api, HostedRepository repository, IGitHubSource source, long actorId,
        UnprotectedBaseApproval? approval = null)
    {
        repository.Validate();
        Wire.Require(actorId > 0, "Missing GitHub actor identity.");
        if (approval != null)
        {
            Wire.Require(approval.Repository == repository && !string.IsNullOrWhiteSpace(approval.OperationId),
                "Unprotected base approval belongs to a different repository or lacks an operation.");
            Branch(approval.BaseBranch);
            Sha(approval.BaseSha);
            Sha(approval.SourceSha);
        }
        this.approval = approval;
        this.api = api;
        this.repository = repository;
        this.source = source;
        this.actorId = actorId;
    }

    static JsonElement Field(JsonElement data, string field) =>
        data.ValueKind == JsonValueKind.Object && data.TryGetProperty(field, out var value)
            ? value : throw new InvalidDataException($"Missing GitHub field {field}.");
    static string Text(JsonElement data, string field) =>
        Field(data, field) is { ValueKind: JsonValueKind.String } value
            ? value.GetString()! : throw new InvalidDataException($"Invalid GitHub string {field}.");
    static long Number(JsonElement data, string field) =>
        Field(data, field) is { ValueKind: JsonValueKind.Number } value && value.TryGetInt64(out var n) && n > 0
            ? n : throw new InvalidDataException($"Invalid GitHub ID {field}.");
    internal static string Sha(string value) =>
        Wire.Commit(value) && value.Length == 40 ? value : throw new InvalidDataException("Expected a full GitHub SHA-1.");
    internal static string Branch(string name)
    {
        Wire.Require(Regex.IsMatch(name, @"\A[a-zA-Z0-9_][a-zA-Z0-9_./-]{0,190}\z") &&
            !name.Contains("..") && name.Split('/').All(x => x.Length > 0 && !x.StartsWith('.') &&
                !x.EndsWith('.') && !x.EndsWith(".lock", StringComparison.OrdinalIgnoreCase)), "Invalid branch name.");
        return name;
    }

    JsonElement Get(string path, bool optional = false) =>
        api.Send(repository, HttpMethod.Get, path, allowMissing: optional);

    void Identity(JsonElement value) =>
        Wire.Require(Number(value, "id") == repository.Id && Text(value, "full_name") == repository.FullName,
            "GitHub repository binding changed.");

    // Before preparation, compare the grant with the actual remote base. Once a
    // plan exists, retain the original pair through merge and compensation. Each
    // caller must still check the observed tip against its stage or prove ancestry.
    string Base(GitPlan plan) =>
        Base(plan.BaseBranch, plan.Strategy, plan.SourceSha, plan.OperationId, Sha(plan.BaseSha));

    string Base(string name, string strategy, string sourceSha, string operationId, string? originalBase = null)
    {
        var meta = Get("");
        Identity(meta);
        string allowed = strategy switch
        {
            "merge" => "allow_merge_commit", "squash" => "allow_squash_merge", "rebase" => "allow_rebase_merge",
            _ => throw new InvalidDataException("Invalid hosted integration strategy.")
        };
        Wire.Require(Field(meta, "archived").ValueKind == JsonValueKind.False &&
            Field(meta, "disabled").ValueKind == JsonValueKind.False &&
            Field(meta, "delete_branch_on_merge").ValueKind == JsonValueKind.False &&
            Field(meta, allowed).ValueKind == JsonValueKind.True, "Unsafe repository or merge settings.");
        var remote = Get("branches/" + Uri.EscapeDataString(Branch(name)));
        var tip = Sha(Text(Field(remote, "commit"), "sha"));
        var protection = Field(remote, "protected").ValueKind;
        Wire.Require(Text(remote, "name") == name && (protection == JsonValueKind.True ||
            protection == JsonValueKind.False && approval != null), "Expected a protected GitHub base.");
        if (approval != null)
            Wire.Require(approval.BaseBranch == name && approval.BaseSha == (originalBase ?? tip) &&
                approval.SourceSha == sourceSha && approval.OperationId == operationId,
                "GitHub base or source differs from this operation's approval.");
        return tip;
    }

    string? Topic(string branch)
    {
        var response = Get("git/ref/heads/" + Branch(branch), true);
        if (response.ValueKind == JsonValueKind.Undefined) return null;
        var obj = Field(response, "object");
        Wire.Require(Text(response, "ref") == "refs/heads/" + branch && Text(obj, "type") == "commit",
            "Unexpected GitHub ref.");
        return Sha(Text(obj, "sha"));
    }

    sealed record Commit(string Tree, string[] Parents, string Message);
    Commit ReadCommit(string sha)
    {
        var data = Get("git/commits/" + Sha(sha));
        var parents = Field(data, "parents");
        Wire.Require(Text(data, "sha") == sha && parents.ValueKind == JsonValueKind.Array,
            "Unexpected GitHub commit.");
        return new(Sha(Text(Field(data, "tree"), "sha")),
            parents.EnumerateArray().Select(x => Sha(Text(x, "sha"))).ToArray(), Text(data, "message"));
    }

    public string ResolveSource(string branch) => Sha(source.Resolve(Branch(branch)));

    public GitPlan Prepare(string baseBranch, string topicBranch, string sourceSha, string strategy, string operationId)
    {
        Branch(topicBranch);
        Sha(sourceSha);
        var baseSha = Base(baseBranch, strategy, sourceSha, operationId);
        if (source is LocalGitHubSource local) local.CheckWorkflows(baseSha, sourceSha, workflows);
        var tree = Sha(source.Tree(sourceSha));
        if (baseSha == sourceSha)
        {
            Wire.Require(ReadCommit(baseSha).Tree == tree, "Unchanged GitHub tree differs.");
            return new(baseBranch, topicBranch, strategy, operationId, baseSha, sourceSha, [], [], baseSha, tree);
        }
        Wire.Require(!topicBranch.Equals(baseBranch, StringComparison.OrdinalIgnoreCase) && Topic(topicBranch) == null,
            "Expected a fresh deployment topic.");
        var commits = source.Commits(baseSha, sourceSha, strategy == "rebase");
        Wire.Require(commits.Length > 0 && commits[^1] == sourceSha && commits.All(x => Sha(x) != baseSha),
            "Invalid hosted commit range.");
        var plan = new GitPlan(baseBranch, topicBranch, strategy, operationId,
            baseSha, sourceSha, commits, [], sourceSha, tree);
        Wire.Require(FindPull(plan) == null, "The deployment topic already has a pull request.");
        return plan;
    }

    // Reconcile a previously attempted create using independent reads. A PR on
    // this fresh topic before the push is confirmed would have unknown ownership.
    bool ReconcileTopic(GitPlan plan)
    {
        if (Topic(plan.TopicBranch) != plan.SourceSha || ReadCommit(plan.SourceSha).Tree != plan.TreeSha ||
            FindPull(plan) != null) return false;
        GitHubPacket.VerifyAdvertisement(plan, api.AdvertiseRefs(repository), expectTopic: true);
        return true;
    }

    public string Push(GitPlan plan)
    {
        Wire.Require(Base(plan) == plan.BaseSha &&
            !plan.BaseBranch.Equals(plan.TopicBranch, StringComparison.OrdinalIgnoreCase) &&
            plan.BaseSha != plan.SourceSha, "Hosted base or topic changed.");
        if (Topic(plan.TopicBranch) is { } tip)
        {
            Wire.Require(tip == plan.SourceSha && ReconcileTopic(plan), "Unverified existing deployment topic.");
        }
        else
        {
            Wire.Require(source.Tree(plan.SourceSha) == plan.TreeSha &&
                source.Commits(plan.BaseSha, plan.SourceSha, plan.Strategy == "rebase").SequenceEqual(plan.Commits),
                "Source no longer matches the approved Git range.");
            var request = GitHubPacket.Create(plan, api.AdvertiseRefs(repository), source.Pack(plan.BaseSha, plan.SourceSha));
            var response = api.ReceivePack(repository, request);
            GitHubPacket.Check(plan.TopicBranch, response, () => ReconcileTopic(plan));
        }
        Wire.Require(Topic(plan.TopicBranch) == plan.SourceSha && Base(plan) == plan.BaseSha,
            "GitHub topic push could not be verified.");
        return plan.SourceSha;
    }

    string Stamp(GitPlan plan) => Wire.Hash(new
    {
        repository.Id, actorId, plan.OperationId, plan.Strategy, plan.TopicBranch,
        plan.BaseBranch, plan.SourceSha, plan.BaseSha, plan.TreeSha
    });

    sealed record RemotePull(Pull Pull, string? MergedSha);

    RemotePull? FindPull(GitPlan p)
    {
        // Request all states to distinguish an absent PR from a closed or merged one.
        string head = Uri.EscapeDataString(repository.Owner + ":" + Branch(p.TopicBranch));
        var rows = Get($"pulls?state=all&head={head}&base={Uri.EscapeDataString(Branch(p.BaseBranch))}&per_page=100");
        Wire.Require(rows.ValueKind == JsonValueKind.Array && rows.GetArrayLength() <= 1, "Ambiguous deployment PR.");
        if (rows.GetArrayLength() == 0) return null;
        string number = Number(rows[0], "number").ToString(CultureInfo.InvariantCulture);
        var pr = Get("pulls/" + number);
        var from = Field(pr, "head");
        var dest = Field(pr, "base");
        Identity(Field(from, "repo"));
        Identity(Field(dest, "repo"));
        Wire.Require(Number(pr, "number") == Number(rows[0], "number") &&
            Number(Field(pr, "user"), "id") == actorId &&
            Text(pr, "body") == Marker(p) && Text(from, "ref") == p.TopicBranch &&
            Text(from, "sha") == p.SourceSha && Text(dest, "ref") == p.BaseBranch &&
            Field(pr, "auto_merge").ValueKind == JsonValueKind.Null, "Unowned or changed deployment PR.");
        if (Field(pr, "merged").ValueKind == JsonValueKind.True)
        {
            Wire.Require(Text(pr, "state") == "closed" && Number(Field(pr, "merged_by"), "id") == actorId,
                "Unattributed PR integration.");
            return new(new(number, p.SourceSha, p.BaseSha, "merged"), Sha(Text(pr, "merge_commit_sha")));
        }
        Wire.Require(Field(pr, "merged").ValueKind == JsonValueKind.False &&
            Text(pr, "state") is "open" or "closed" && Text(dest, "sha") == p.BaseSha &&
            Field(pr, "draft").ValueKind == JsonValueKind.False, "Draft or stale deployment PR.");
        if (Text(pr, "state") == "closed") return new(new(number, p.SourceSha, p.BaseSha, "closed"), null);
        var ready = Field(pr, "mergeable").ValueKind == JsonValueKind.True && Text(pr, "mergeable_state") == "clean";
        return new(new(number, p.SourceSha, p.BaseSha, ready ? "ready" : "pending"), null);
    }

    string Marker(GitPlan plan) => "<!-- vaw-deployment-1 " + Stamp(plan) + " -->";

    public Pull? InspectPull(GitPlan plan) => FindPull(plan)?.Pull;

    public Pull EnsurePull(GitPlan plan) => EnsurePull(plan, plan);

    // Only Rollback can supply a different plan, generated and verified by
    // Compensation. Its branch and tip are checked against the original grant.
    Pull EnsurePull(GitPlan plan, GitPlan original)
    {
        Wire.Require(Topic(plan.TopicBranch) == plan.SourceSha, "GitHub PR head changed.");
        var existing = FindPull(plan);
        Wire.Require(Base(original) == plan.BaseSha, "GitHub PR base changed.");
        if (existing != null)
        {
            Wire.Require(existing.Pull.State != "closed", "The deployment PR was closed.");
            return existing.Pull;
        }
        var created = api.Send(repository, HttpMethod.Post, "pulls", new
        {
            title = "VAW delivery " + plan.OperationId,
            head = plan.TopicBranch, @base = plan.BaseBranch, body = Marker(plan), maintainer_can_modify = false
        });
        var actual = InspectPull(plan) ?? throw new Uncertain("Created GitHub PR is not visible.");
        Wire.Require(Number(created, "number").ToString(CultureInfo.InvariantCulture) == actual.Number,
            "GitHub PR number changed.");
        return actual;
    }

    public void CloseUnmerged(GitPlan plan, Pull? expected)
    {
        if (plan.SourceSha == plan.BaseSha) return;
        var prior = InspectPull(plan);
        if (prior == null && expected == null) return;
        if (prior == null || expected == null || prior.Number != expected.Number ||
            prior.Head != expected.Head || prior.Base != expected.Base || prior.State == "merged")
            throw new Uncertain("Cannot attribute the current PR to the recorded attempt.");
        Wire.Require(Topic(plan.TopicBranch) == plan.SourceSha && Base(plan) == plan.BaseSha,
            "Hosted PR changed before recovery.");
        if (prior.State == "closed") return;
        api.Send(repository, HttpMethod.Patch, "pulls/" + prior.Number, new { state = "closed" });
        Wire.Require(InspectPull(plan) == (prior with { State = "closed" }) &&
            Topic(plan.TopicBranch) == plan.SourceSha && Base(plan) == plan.BaseSha,
            "Hosted PR closure could not be verified.");
    }

    string Merge(GitPlan p, GitPlan original)
    {
        var actual = FindPull(p) ?? throw new Uncertain("Expected GitHub PR is unavailable.");
        if (actual.MergedSha != null) return actual.MergedSha;
        if (actual.Pull.State != "ready")
            throw new Waiting("PR_PENDING", "GitHub branch protections or checks are pending on PR " + actual.Pull.Number);
        Wire.Require(Topic(p.TopicBranch) == p.SourceSha && Base(original) == p.BaseSha,
            "GitHub merge inputs changed.");
        // The API accepts a head SHA guard only. Check the base again through
        // the actual commit parents below, including after a lost response.
        var result = api.Send(repository, HttpMethod.Put, $"pulls/{actual.Pull.Number}/merge",
            new { sha = p.SourceSha, merge_method = p.Strategy });
        if (Field(result, "merged").ValueKind != JsonValueKind.True)
            throw new Uncertain("GitHub did not confirm the merge.");
        return Sha(Text(result, "sha"));
    }

    GitPlan Prove(GitPlan p, string actual, bool compensation = false)
    {
        Sha(actual);
        Wire.Require(p.IntegratedCommits.Length == 0 || p.IntegratedSha == actual,
            "GitHub integration changed after confirmation.");
        string cursor = actual;
        int count = p.Strategy == "rebase" ? p.Commits.Length : 1;
        var integrated = new string[count];
        for (int i = count - 1; i >= 0; --i)
        {
            var commit = ReadCommit(cursor);
            string tree = i == count - 1 ? p.TreeSha : source.Tree(p.Commits[i]);
            Wire.Require(commit.Tree == tree && (p.Strategy == "merge"
                    ? commit.Parents.SequenceEqual([p.BaseSha, p.SourceSha])
                    : commit.Parents.Length == 1),
                "GitHub integrated tree or parent set differs.");
            integrated[i] = cursor;
            cursor = commit.Parents[0];
        }
        Wire.Require(cursor == p.BaseSha && (!compensation || count == 1) &&
            (p.IntegratedCommits.Length == 0 || integrated.SequenceEqual(p.IntegratedCommits)),
            "Unexpected GitHub integration ancestry.");
        return p with { IntegratedSha = actual, IntegratedCommits = integrated };
    }

    public string Integrate(GitPlan plan) => ConfirmIntegration(plan, Merge(plan, plan)).IntegratedSha;

    public GitPlan ConfirmIntegration(GitPlan prepared, string observedSha)
    {
        Wire.Require(Base(prepared) == observedSha, "GitHub integration is no longer current.");
        if (prepared.SourceSha == prepared.BaseSha)
        {
            Wire.Require(prepared.BaseSha == observedSha && ReadCommit(observedSha).Tree == prepared.TreeSha,
                "Unchanged repository moved.");
            return prepared;
        }
        Wire.Require(Topic(prepared.TopicBranch) == prepared.SourceSha && FindPull(prepared)?.MergedSha == observedSha,
            "Unverified hosted merge.");
        var confirmed = Prove(prepared, observedSha);
        VerifyTip(prepared, observedSha, prepared);
        return confirmed;
    }

    // GitHub's PR and ref reads are separate observations. A long rebased
    // history can take many requests to verify. Sample both tips last.
    void VerifyTip(GitPlan plan, string expected, GitPlan original)
    {
        Wire.Require(Topic(plan.TopicBranch) == plan.SourceSha &&
            Base(original) == expected, "GitHub refs changed during verification.");
    }

    // This inverse tree is safe only while the exact integrated tip is current.
    // A later change requires reconciliation, even if it appears unrelated.
    GitPlan? Compensation(GitPlan p, bool create)
    {
        string topic = "vaw-recover/" + Stamp(p);
        string title = "VAW compensation " + Stamp(p) + " " + p.IntegratedSha;
        Wire.Require(!topic.Equals(p.BaseBranch, StringComparison.OrdinalIgnoreCase) &&
            !topic.Equals(p.TopicBranch, StringComparison.OrdinalIgnoreCase), "Recovery ref collides with a branch.");
        var existing = Topic(topic);
        if (existing == null && !create) return null;
        string priorTree = ReadCommit(p.BaseSha).Tree;
        if (existing == null)
        {
            Wire.Require(Base(p) == p.IntegratedSha, "GitHub recovery base changed.");
            var response = api.Send(repository, HttpMethod.Post, "git/commits",
                new { message = title, tree = priorTree, parents = new[] { p.IntegratedSha } });
            existing = Sha(Text(response, "sha"));
            Verify(existing);
            Wire.Require(Base(p) == p.IntegratedSha, "GitHub recovery base changed before creating the ref.");
            api.Send(repository, HttpMethod.Post, "git/refs", new { @ref = "refs/heads/" + topic, sha = existing });
            Wire.Require(Topic(topic) == existing, "Unconfirmed recovery topic.");
        }
        Verify(existing);
        return new(p.BaseBranch, topic, p.Strategy, "recover/" + p.OperationId,
            p.IntegratedSha, existing, [existing], [], existing, priorTree);

        void Verify(string sha)
        {
            var undo = ReadCommit(sha);
            Wire.Require(undo.Tree == priorTree && undo.Parents.SequenceEqual([p.IntegratedSha]) &&
                undo.Message.TrimEnd('\n') == title, "Recovery commit ownership changed.");
        }
    }

    public GitObservation Observe(GitPlan plan)
    {
        var tip = Base(plan);
        if (plan.SourceSha == plan.BaseSha)
        {
            ConfirmIntegration(plan, tip);
            return new(tip, null, true, true, false, null);
        }
        var topic = Topic(plan.TopicBranch);
        Wire.Require(topic == null || topic == plan.SourceSha, "Unowned deployment topic.");
        var pr = FindPull(plan);
        if (pr?.MergedSha == null)
        {
            Wire.Require(tip == plan.BaseSha && plan.IntegratedCommits.Length == 0 && (pr == null || topic != null),
                "Missing integration evidence or external base movement.");
            return new(tip, topic, topic != null, false, false, null);
        }
        Wire.Require(topic == plan.SourceSha, "The merged topic disappeared.");
        var confirmed = Prove(plan, pr.MergedSha);
        if (tip == pr.MergedSha)
        {
            VerifyTip(plan, tip, plan);
            return new(tip, topic, true, true, false, null);
        }
        var undo = Compensation(confirmed, false) ?? throw new Uncertain("Another commit followed the delivery.");
        Wire.Require(FindPull(undo)?.MergedSha == tip, "Unattributed GitHub recovery or later edits.");
        Prove(undo, tip, compensation: true);
        VerifyTip(undo, tip, confirmed);
        return new(tip, topic, true, true, true, tip);
    }

    public string Rollback(GitPlan plan)
    {
        var before = Observe(plan);
        if (plan.SourceSha == plan.BaseSha || !before.Integrated || before.Reverted) return before.BaseTip;
        var confirmed = ConfirmIntegration(plan, before.BaseTip);
        var recovery = Compensation(confirmed, true)!;
        EnsurePull(recovery, confirmed);
        var result = Merge(recovery, confirmed);
        var after = Observe(confirmed);
        Wire.Require(after.Reverted && after.RevertSha == result, "Recovery PR has not been verified.");
        return result;
    }

    public bool VerifyRecovered(GitPlan plan) => Observe(plan) is { Reverted: true };
}
