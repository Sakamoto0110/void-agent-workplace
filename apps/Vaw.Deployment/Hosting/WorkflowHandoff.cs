using System.Globalization;

namespace Vaw.Deployment;

// Evidence that GitHub is running prerequisites for a job it has yet to list.
// This cannot satisfy a check or participate in artifact handoff.
internal sealed record PendingWorkflow(string Run, int Attempt, bool Queued, DateTimeOffset Since);

internal interface IPhaseChecks
{
    bool Deferred(Target member, CheckPolicy check, CheckRun[] observed);
    CheckRun[] ChecksWithDependencies(Target member, GitPlan plan, int retry, bool integrated,
        CancellationToken cancellationToken, Pull? pull, CheckRun[]? previous,
        IReadOnlyDictionary<string, CheckRun[]> completed, Dictionary<string, PendingWorkflow> pending);
}

internal sealed record HandoffContext(Policy Policy, GitHubBinding Binding,
    IReadOnlyDictionary<string, CheckRun[]> Completed)
{
    internal bool Supplies(string member, string workflow) =>
        Binding.Members.Any(m => m.Workflows.Any(w => w.Handoff is { } h &&
            h.Member == member && h.Workflow == workflow));

    // The package workflow can call the same CI workflow as the automatic push.
    // Running both on a shared concurrency group can cancel the mandatory gate.
    internal bool Deferred(Target member, string workflow, IReadOnlyList<CheckRun> observed) =>
        Supplies(member.Id, workflow) && member.Checks.Any(c => !Supplies(member.Id, c.Workflow) &&
            !observed.Any(r => r.Name == c.Name && r.Workflow == c.Workflow && r.Publisher == c.Publisher &&
                r.State == "success"));
}

internal sealed record WorkflowInputNames(string Repository, string Run, string Artifact, string ArchiveSha256,
    string CatalogSha256, string ReceiptSha256);

internal sealed record WorkflowHandoff(string Member, string Workflow, string Check, WorkflowArtifact Artifact,
    WorkflowInputNames Inputs)
{
    static bool DispatchOnly(HostedWorkflow workflow) => workflow.CandidateEvent == "workflow_dispatch" &&
        workflow.IntegratedEvent == "workflow_dispatch";

    internal void Validate(HostedWorkflow consumer)
    {
        Wire.Require(DispatchOnly(consumer) && Wire.IsId(Member) && !string.IsNullOrWhiteSpace(Check) &&
            !string.IsNullOrWhiteSpace(Workflow), "Invalid dependent workflow.");
        WorkflowArtifacts.Validate(Artifact);
        string[] names = [Inputs.Repository, Inputs.Run, Inputs.Artifact, Inputs.ArchiveSha256,
            Inputs.CatalogSha256, Inputs.ReceiptSha256];
        foreach (var values in new[] { consumer.CandidateInputs, consumer.IntegratedInputs })
        {
            Wire.Unique(values.Keys.Concat(names), "dispatch input");
            var combined = new Dictionary<string, string>(values);
            foreach (var key in names) combined.Add(key, "");
            HostedWorkflow.ValidateInputs(combined);
        }
    }

    internal (Target Target, HostedMember Binding, HostedWorkflow Workflow, CheckPolicy Check)
        Producer(GitHubBinding binding, Policy policy, Target consumer)
    {
        Wire.Require(consumer.Id != Member && consumer.DependsOn.Contains(Member),
            "A workflow artifact requires a direct policy dependency.");
        var target = policy.Members.SingleOrDefault(m => m.Id == Member)
            ?? throw new InvalidDataException("Missing producer target.");
        Wire.Require(target.RetainRelease == null, "CI on an unchanged base cannot replace a retained release.");
        var producer = binding.Members.SingleOrDefault(m => m.Member == Member)
            ?? throw new InvalidDataException("Missing producer binding.");
        var workflow = producer.Workflows.SingleOrDefault(w => w.Path == Workflow)
            ?? throw new InvalidDataException("Unknown producer workflow.");
        var check = target.Checks.SingleOrDefault(c => c.Name == Check && c.Workflow == Workflow)
            ?? throw new InvalidDataException("Unknown producer job.");
        Wire.Require(DispatchOnly(workflow) && target.Remote == producer.Repository.FullName &&
            check.Publisher == workflow.PublisherId.ToString(CultureInfo.InvariantCulture),
            "Producer needs an approved publisher and a fresh dispatch in each phase.");
        return (target, producer, workflow, check);
    }

    internal Dictionary<string, string> Bind(Dictionary<string, string> values, HostedRepository repo,
        string run, ArtifactProof proof)
    {
        var inputs = new Dictionary<string, string>(values)
        {
            { Inputs.Repository, repo.FullName }, { Inputs.Run, run }, { Inputs.Artifact, Artifact.Name },
            { Inputs.ArchiveSha256, proof.ArchiveSha256 }, { Inputs.CatalogSha256, proof.CatalogSha256 },
            { Inputs.ReceiptSha256, proof.ReceiptSha256 }
        };
        HostedWorkflow.ValidateInputs(inputs);
        return inputs;
    }
}

internal sealed partial class GitHubActions
{
    // Write once, before the HTTP request. Bind the immutable producer proof to
    // the returned consumer run in the acknowledgement, never overwrite inputs.
    sealed record DispatchProof(string RequestHash, bool Integrated, string Key, long ActorId,
        HostedRepository Consumer, HostedWorkflow Workflow, string Head, string Branch, string Tree,
        HostedRepository Producer, string ProducerRevision, string Version, CheckRun Job, ArtifactProof Artifact,
        Dictionary<string, string> Inputs);

    static string? Seal(DispatchProof? proof, long? run) => proof == null ? null : Wire.Hash(new { proof, run });

    string HandoffPath(HostedWorkflow wf, bool integrated)
    {
        var address = Wire.Hash(new { request.Key, binding.Member, wf.Path, integrated });
        return $"Recovery/deployment/actions/{address}.inputs.json";
    }

    RunPin CandidatePin(HostedWorkflow wf, GitPlan plan)
    {
        var key = PinKey(wf, false, plan.SourceSha,
            plan.SourceSha == plan.BaseSha ? plan.BaseBranch : plan.TopicBranch, plan.BaseSha);
        if (!files.Exists(PinPath(key))) throw new Uncertain("Missing candidate dispatch receipt.");
        var candidate = files.Read<RunPin>(PinPath(key));
        Wire.Require(candidate.Key == key && candidate.Run > 0, "Invalid candidate dispatch receipt.");
        return candidate;
    }

    void CheckDispatchRef(string branch, string sha, CancellationToken ct)
    {
        var row = Get("git/ref/heads/" + GitHubRepository.Branch(branch), ct);
        var target = Field(row, "object");
        Wire.Require(Text(row, "ref") == "refs/heads/" + branch && Text(target, "type") == "commit" &&
            Text(target, "sha") == sha, "The workflow dispatch branch changed.");
    }

    DispatchProof ReadProof(HostedWorkflow wf, bool integrated, RunPin pin)
    {
        var path = HandoffPath(wf, integrated);
        if (!files.Exists(path)) throw new Uncertain("Missing workflow dispatch input receipt.");
        var proof = files.Read<DispatchProof>(path);
        Wire.Require(pin.Run > 0 && pin.HandoffSha256 == Seal(proof, pin.Run) && pin.Key == proof.Key &&
            proof.RequestHash == Wire.Hash(request) && proof.Integrated == integrated && proof.ActorId == actorId &&
            proof.Consumer == binding.Repository && Wire.Hash(proof.Workflow) == Wire.Hash(wf),
            "Stale or changed workflow dispatch input receipt.");
        return proof;
    }

    DispatchProof ResolveHandoff(HandoffContext context, Target member, GitPlan plan, HostedWorkflow wf,
        bool integrated, int retry, RunPin? pin, RunPin? candidate, string key, CancellationToken ct)
    {
        var mapping = wf.Handoff!;
        var (target, producer, upstream, check) = mapping.Producer(context.Binding, context.Policy, member);
        var source = request.Sources.Single(s => s.Id == target.Id);
        var jobs = context.Completed.GetValueOrDefault(target.Id)
            ?? throw new InvalidDataException("Missing same-phase producer checks.");
        Wire.Require(Wire.Same(jobs.Select(j => j.Name), target.Checks.Select(c => c.Name)) &&
            jobs.All(j => j.State == "success"), "Incomplete or failed producer checks.");
        var job = jobs.Single(j => j.Name == check.Name);
        var provider = new GitHubActions(api, producer, actorId, files, request);
        long runId = provider.ConfirmProducer(source, target, upstream, check, job, integrated, retry, ct);
        DispatchProof? prior = null;
        ArtifactProof artifact;
        if (pin == null)
        {
            if (files.Exists(HandoffPath(wf, integrated)))
                throw new Uncertain("Reconcile the existing dependent dispatch before proceeding.");
            artifact = WorkflowArtifacts.Verify(api, producer.Repository, runId, job.Head,
                source.Version, mapping.Artifact, ct);
        }
        else
        {
            prior = ReadProof(wf, integrated, pin);
            artifact = prior.Artifact;
        }
        var inputs = mapping.Bind(integrated ? wf.IntegratedInputs : wf.CandidateInputs,
            producer.Repository, job.Run, artifact);
        var proof = new DispatchProof(Wire.Hash(request), integrated, key, actorId, binding.Repository, wf,
            integrated ? plan.IntegratedSha : plan.SourceSha,
            integrated || plan.BaseSha == plan.SourceSha ? plan.BaseBranch : plan.TopicBranch, plan.TreeSha,
            producer.Repository, upstream.Blob, source.Version, job, artifact, inputs);
        Wire.Require(prior == null || Wire.Hash(prior) == Wire.Hash(proof), "Producer or dispatch inputs changed.");
        if (candidate != null)
        {
            var earlier = ReadProof(wf, false, candidate);
            Wire.Require(earlier.Job.Run != job.Run && earlier.Artifact.Id != artifact.Id,
                "Integrated CI cannot reuse a candidate run or artifact.");
        }
        // An artifact download can take significant time. A rerun during the
        // transfer must not be allowed to change the producing job.
        if (pin == null || retry > pin.Retry)
            provider.ConfirmProducer(source, target, upstream, check, job, integrated, retry, ct);
        WorkflowArtifacts.Recheck(api, producer.Repository, runId, job.Head, source.Version,
            mapping.Artifact, artifact, ct);
        return proof;
    }

    long ConfirmProducer(Source source, Target target, HostedWorkflow wf, CheckPolicy check, CheckRun job,
        bool integrated, int retry, CancellationToken ct)
    {
        var hosted = job.Hosted ?? throw new InvalidDataException("Missing producer Actions evidence.");
        var branch = integrated || source.Base == source.Head ? target.BaseBranch : source.Topic;
        var sha = GitHubRepository.Sha(job.Head);
        Wire.Require(job.Base == source.Base && (integrated && source.Head != source.Base || sha == source.Head) &&
            job.Attempt > 0 && hosted.RunAttempt == job.Attempt && hosted.WorkflowHead == sha &&
            hosted.CheckedSha == sha && hosted.Event == "workflow_dispatch" && hosted.PreviewSha == null &&
            hosted.JobState == "success" && hosted.WorkflowState == "success" &&
            hosted.RepositoryId == binding.Repository.Id && hosted.WorkflowId == wf.Id &&
            job.Workflow == wf.Path && job.Publisher == check.Publisher, "Untrusted producer evidence.");
        var key = PinKey(wf, integrated, sha, branch, source.Base);
        if (!files.Exists(PinPath(key))) throw new InvalidDataException("Missing same-phase producer dispatch.");
        var pin = files.Read<RunPin>(PinPath(key));
        Wire.Require(pin.Key == key && pin.Retry == retry && pin.MinimumAttempt == job.Attempt &&
            pin.Preview == null && pin.Run > 0 && pin.Run.Value.ToString(CultureInfo.InvariantCulture) == job.Run,
            "Different producer run, attempt or phase.");
        CheckRevision(wf, sha, ct);
        var commit = Get("git/commits/" + sha, ct);
        Wire.Require(Text(commit, "sha") == sha && Text(Field(commit, "tree"), "sha") == hosted.Tree,
            "Producer commit tree changed.");
        var run = Get($"actions/runs/{pin.Run}", ct);
        Wire.Require(Id(run) == pin.Run && Matches(run, wf, "workflow_dispatch", branch, sha, null) &&
            Field(run, "run_attempt").GetInt32() == job.Attempt && Text(run, "status") == "completed" &&
            Text(run, "conclusion") == "success" &&
            ReadJobs([check], wf, pin, run, job.Attempt, sha, source.Base, hosted.Tree, "workflow_dispatch", null,
                null, ct).SingleOrDefault() == job, "Producer job or run changed before consumption.");
        return pin.Run!.Value;
    }
}
