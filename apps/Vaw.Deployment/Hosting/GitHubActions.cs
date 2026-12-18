using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Vaw.Deployment;

// Persist run identity, not access tokens. Losing an acknowledgment must never
// cause a second workflow dispatch or silently substitute another green run.
internal sealed partial class GitHubActions(IGitHubApi api, HostedMember binding, long actorId, Store files, Request request)
{
    sealed record RunPin(string Key, long? Run, string? Preview, int Retry = 0, int MinimumAttempt = 1,
        CheckRun[]? Retained = null)
    {
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public string? HandoffSha256 { get; init; }
    }

    // Keep the exact field names and order of existing dispatch keys.
    string PinKey(HostedWorkflow wf, bool integrated, string sha, string branch, string baseSha)
        => Wire.Hash(new { request, binding.Repository, wf.Id, integrated, sha, branch, BaseSha = baseSha });

    static string PinPath(string key) => $"Recovery/deployment/actions/{key}.json";

    void CheckRevision(HostedWorkflow wf, string sha, CancellationToken ct)
    {
        var workflow = Get($"actions/workflows/{wf.Id}", ct);
        Wire.Require(Id(workflow) == wf.Id && Text(workflow, "state") == "active" &&
            Text(workflow, "path") == wf.Path &&
            Text(Get($"contents/{wf.Path}?ref={sha}", ct), "sha") == wf.Blob, "Workflow revision changed.");
    }

    static JsonElement Field(JsonElement item, string name)
        => item.ValueKind == JsonValueKind.Object && item.TryGetProperty(name, out var field)
            ? field : throw new InvalidDataException("Missing GitHub Actions field " + name);
    static string Text(JsonElement item, string name) => Field(item, name).GetString()
        ?? throw new InvalidDataException("Expected GitHub Actions string " + name);
    static long Id(JsonElement item, string name = "id") =>
        Field(item, name).TryGetInt64(out long value) && value > 0
            ? value : throw new InvalidDataException("Invalid GitHub Actions identity.");
    static DateTimeOffset? Timestamp(JsonElement item, string field)
    {
        if (!item.TryGetProperty(field, out var value) || value.ValueKind == JsonValueKind.Null) return null;
        if (!value.TryGetDateTimeOffset(out var at)) throw new InvalidDataException("Invalid job timestamp.");
        return at.ToUniversalTime();
    }

    JsonElement Get(string path, CancellationToken ct) =>
        api.Send(binding.Repository, HttpMethod.Get, path, cancellationToken: ct);

    IEnumerable<JsonElement> List(string path, string field, CancellationToken ct)
    {
        int? total = null;
        for (int page = 1; page <= 10; page++)
        {
            var result = Get($"{path}&per_page=100&page={page}", ct);
            var rows = Field(result, field);
            int count = Field(result, "total_count").GetInt32();
            total ??= count;
            Wire.Require(count is >= 0 and <= 1000 && count == total &&
                rows.GetArrayLength() == Math.Min(100, count - (page - 1) * 100), "Incomplete hosted CI inventory.");
            foreach (var item in rows.EnumerateArray()) yield return item;
            if (rows.GetArrayLength() < 100 || page * 100 >= Field(result, "total_count").GetInt32()) yield break;
        }
        throw new Uncertain("Incomplete GitHub Actions inventory.");
    }

    string? Preview(GitPlan plan, Pull? pull, RunPin? pin, CancellationToken ct, out RunPin? confirmedMerge)
    {
        confirmedMerge = null;
        if (pull == null || !long.TryParse(pull.Number, NumberStyles.None, CultureInfo.InvariantCulture, out long number) ||
            number < 1) throw new InvalidDataException("PR workflow requires its admitted pull request.");
        var row = Get($"pulls/{number}", ct);
        var head = Field(row, "head");
        var basis = Field(row, "base");
        Wire.Require(Id(row, "number") == number && Id(Field(head, "repo")) == binding.Repository.Id &&
            Id(Field(basis, "repo")) == binding.Repository.Id && Text(head, "sha") == plan.SourceSha &&
            Text(head, "ref") == plan.TopicBranch && Text(basis, "ref") == plan.BaseBranch,
            "CI pull request identity changed.");
        // After integration GitHub reports the actual merge, not the test merge.
        // Verify both against the original plan before reusing a run identity.
        string sha;
        if (Field(row, "merged").GetBoolean())
        {
            if (pin?.Run == null || pin.Preview == null) throw new Uncertain("Missing pre-merge CI evidence.");
            string basisSha = Text(basis, "sha");
            Wire.Require(pull.Head == plan.SourceSha && pull.Base == plan.BaseSha &&
                Text(row, "state") == "closed" && Id(Field(row, "user")) == actorId &&
                Id(Field(row, "merged_by")) == actorId && plan.IntegratedCommits.Length > 0 &&
                plan.IntegratedCommits[^1] == plan.IntegratedSha && Text(row, "merge_commit_sha") == plan.IntegratedSha &&
                (basisSha == plan.BaseSha || basisSha == plan.IntegratedSha), "CI merge identity changed.");
            sha = GitHubRepository.Sha(pin.Preview);
            confirmedMerge = pin;
        }
        else
        {
            Wire.Require(Text(basis, "sha") == plan.BaseSha && Text(row, "state") == "open", "PR base changed.");
            if (Field(row, "merge_commit_sha").ValueKind == JsonValueKind.Null) return null;
            sha = GitHubRepository.Sha(Text(row, "merge_commit_sha"));
        }
        var commit = Get("git/commits/" + sha, ct);
        Wire.Require(Text(commit, "sha") == sha && Text(Field(commit, "tree"), "sha") == plan.TreeSha &&
            Field(commit, "parents").EnumerateArray().Select(p => Text(p, "sha"))
                .SequenceEqual([plan.BaseSha, plan.SourceSha]) && (pin == null || pin.Preview == sha),
                "Unexpected PR test merge.");
        return sha;
    }

    bool Matches(JsonElement run, HostedWorkflow workflow, string trigger, string branch, string sha, Pull? pull,
        RunPin? confirmedMerge = null)
    {
        string path = Text(run, "path");
        if (Id(run, "workflow_id") != workflow.Id ||
            !(path == workflow.Path || path == workflow.Path + "@" + branch ||
                path == workflow.Path + "@refs/heads/" + branch || path == workflow.Path + "@" + sha) ||
            Text(run, "event") != trigger || Text(run, "head_sha") != sha || Text(run, "head_branch") != branch ||
            Id(Field(run, "repository")) != binding.Repository.Id ||
            Id(Field(run, "head_repository")) != binding.Repository.Id) return false;
        if (Id(Field(run, "actor")) != actorId ||
            Field(run, "run_attempt").GetInt32() > 1 && Id(Field(run, "triggering_actor")) != actorId) return false;
        if (trigger != "pull_request") return true;
        var associations = Field(run, "pull_requests");
        // GitHub can remove the PR association on closure. This exception cannot
        // admit a new run or attempt, or override a conflicting association.
        if (associations.GetArrayLength() == 0)
            return confirmedMerge != null && confirmedMerge.Run == Id(run) &&
                Field(run, "run_attempt").GetInt32() == confirmedMerge.MinimumAttempt &&
                Text(run, "status") == "completed" && Text(run, "conclusion") == "success";
        return associations.EnumerateArray().Any(p =>
            Id(p, "number").ToString(CultureInfo.InvariantCulture) == pull?.Number &&
            Text(Field(p, "head"), "sha") == sha && Text(Field(p, "base"), "sha") == pull!.Base &&
            Id(Field(Field(p, "head"), "repo")) == binding.Repository.Id &&
            Id(Field(Field(p, "base"), "repo")) == binding.Repository.Id);
    }

    public CheckRun[] Observe(Target member, GitPlan plan, bool integrated, Pull? pull, int retry,
        CheckRun[]? previous, CancellationToken ct, HandoffContext? context = null,
        Dictionary<string, PendingWorkflow>? pending = null)
    {
        Wire.Require(member.Id == binding.Member, "CI binding mismatch.");
        Wire.Require(context != null || binding.Workflows.All(w => w.Handoff == null),
            "A dependent dispatch requires completed checks from this phase.");
        List<CheckRun> checks = [];
        foreach (var wf in binding.Workflows.OrderBy(w => context?.Supplies(member.Id, w.Path) == true))
        {
            ct.ThrowIfCancellationRequested();
            if (context?.Deferred(member, wf.Path, checks) == true) continue;
            var trigger = integrated ? wf.IntegratedEvent : wf.CandidateEvent;
            var sha = integrated ? plan.IntegratedSha : plan.SourceSha;
            var branch = integrated || plan.BaseSha == plan.SourceSha ? plan.BaseBranch : plan.TopicBranch;
            CheckRevision(wf, sha, ct);
            string key = PinKey(wf, integrated, sha, branch, plan.BaseSha);
            string path = PinPath(key);
            var pin = files.Exists(path) ? files.Read<RunPin>(path) : null;
            if (pin != null)
            {
                Wire.Require(pin.Key == key && retry >= pin.Retry, "Stale GitHub Actions receipt.");
                if (pin.Run == null) throw new Uncertain("Reconcile the unacknowledged workflow dispatch.");
            }
            string? preview = null;
            RunPin? confirmedMerge = null;
            if (trigger == "pull_request")
            {
                preview = Preview(plan, pull, pin, ct, out confirmedMerge);
                if (preview == null) continue;
            }
            if (trigger == "workflow_dispatch")
            {
                bool linked = wf.Handoff != null || context?.Supplies(member.Id, wf.Path) == true;
                var candidate = integrated && (linked || plan.BaseSha == plan.SourceSha)
                    ? CandidatePin(wf, plan) : null;
                var handoff = wf.Handoff == null ? null : ResolveHandoff(context!, member, plan, wf, integrated,
                    retry, pin, candidate, key, ct);
                Wire.Require(handoff != null || pin?.HandoffSha256 == null, "Missing dispatch input binding.");
                if (pin == null)
                {
                    if (linked || member.RetainRelease != null) CheckDispatchRef(branch, sha, ct);
                    var inputs = handoff?.Inputs ?? (integrated ? wf.IntegratedInputs : wf.CandidateInputs);
                    var intent = new RunPin(key, null, null)
                    {
                        HandoffSha256 = Seal(handoff, null)
                    };
                    var reply = api.SendWithIntent(binding.Repository, HttpMethod.Post,
                        $"actions/workflows/{wf.Id}/dispatches", new { @ref = branch, inputs },
                        () =>
                        {
                            if (handoff != null) files.Put(HandoffPath(wf, integrated), handoff);
                            files.Put(path, intent);
                        }, ct);
                    if (reply.ValueKind != JsonValueKind.Object) throw new Uncertain("No dispatch receipt.");
                    long runId = Id(reply, "workflow_run_id");
                    pin = intent with { Run = runId, HandoffSha256 = Seal(handoff, runId) };
                    files.Put(path, pin, true);
                }
                Wire.Require(candidate == null || candidate.Run != pin.Run,
                    "The integrated gate needs a separate workflow dispatch.");
            }
            else
            {
                var listing = $"actions/workflows/{wf.Id}/runs?head_sha={sha}&event={trigger}";
                var candidates = List(listing, "workflow_runs", ct)
                    .Where(x => Matches(x, wf, trigger, branch, sha, pull, confirmedMerge))
                    .Take(2).ToArray();
                if (candidates.Length == 0) continue;
                Wire.Require(candidates.Length == 1, "Ambiguous workflow run for the candidate.");
                long candidate = Id(candidates[0]);
                if (pin == null)
                {
                    pin = new(key, candidate, preview);
                    files.Put(path, pin);
                }
                Wire.Require(pin.Run == candidate, "GitHub replaced the admitted workflow run.");
            }
            var run = Get($"actions/runs/{pin.Run}", ct);
            Wire.Require(Id(run) == pin.Run && Matches(run, wf, trigger, branch, sha, pull, confirmedMerge),
                "GitHub workflow result belongs to different inputs.");
            int attempt = Field(run, "run_attempt").GetInt32();
            Wire.Require(attempt > 0 && !string.IsNullOrWhiteSpace(Text(run, "status")), "Invalid run attempt.");
            if (attempt < pin.MinimumAttempt) continue;
            Wire.Require(attempt == pin.MinimumAttempt, "Unexpected rerun outside the admitted retry.");
            var failed = previous?.Where(r => r.Workflow == wf.Path && !r.Running && !r.Queued &&
                r.State != "success").ToArray() ?? [];
            if (retry > pin.Retry && failed.Length > 0)
            {
                Wire.Require(failed.All(c => c.Run == pin.Run!.Value.ToString(CultureInfo.InvariantCulture)),
                    "Failed run identity changed before retry.");
                if (attempt == failed.Max(x => x.Hosted?.RunAttempt ?? x.Attempt))
                {
                    if (Text(run, "status") != "completed") continue;
                    Wire.Require(Text(run, "conclusion") != "success" && attempt < int.MaxValue,
                        "Stale failed job or invalid attempt.");
                    // A lost reply is reconciled by observing the next attempt on the same run.
                    // A different member can fail again while this run is still
                    // queued. Keep successful job identities across empty polls.
                    var retained = previous!.Concat(pin.Retained ?? []).Where(c => c.Workflow == wf.Path &&
                        c.Run == pin.Run!.Value.ToString(CultureInfo.InvariantCulture))
                        .DistinctBy(c => c.Name).Where(c => c.Hosted?.JobState == "success").ToArray();
                    var intent = pin with { Retry = retry, MinimumAttempt = attempt + 1, Retained = retained };
                    api.SendWithIntent(binding.Repository, HttpMethod.Post, $"actions/runs/{pin.Run}/rerun-failed-jobs",
                        null, () => files.Put(path, intent, true), ct);
                    continue;
                }
            }
            if (attempt > pin.MinimumAttempt || retry > pin.Retry)
                files.Put(path, pin with { MinimumAttempt = attempt, Retry = retry }, true);
            checks.AddRange(ReadJobs(member.Checks.Where(c => c.Workflow == wf.Path), wf, pin, run, attempt,
                sha, plan.BaseSha, plan.TreeSha, trigger, preview, previous, ct, pending));
        }
        return checks.ToArray();
    }

    IEnumerable<CheckRun> ReadJobs(IEnumerable<CheckPolicy> expected, HostedWorkflow wf, RunPin pin, JsonElement run,
        int attempt, string sha, string baseSha, string tree, string trigger, string? preview, CheckRun[]? previous,
        CancellationToken ct, Dictionary<string, PendingWorkflow>? pending = null)
    {
        var jobs = List($"actions/runs/{pin.Run}/jobs?filter=latest", "jobs", ct).ToArray();
        JsonElement[]? history = null;
        foreach (var required in expected)
        {
            var matches = jobs.Where(j => Text(j, "name") == required.Name).ToArray();
            var priorRun = (previous ?? []).Concat(pin.Retained ?? []).FirstOrDefault(r =>
                r.Workflow == wf.Path && r.Name == required.Name &&
                r.Run == pin.Run!.Value.ToString(CultureInfo.InvariantCulture));
            var prior = priorRun?.Hosted;
            if (matches.Length == 0 && prior is { JobState: "success" } && priorRun!.Attempt < attempt)
            {
                history ??= List($"actions/runs/{pin.Run}/jobs?filter=all", "jobs", ct).ToArray();
                matches = history.Any(j => Text(j, "name") == required.Name &&
                    Field(j, "run_attempt").GetInt32() >= priorRun.Attempt && Id(j) != prior.JobId)
                    ? [] : history.Where(j => Id(j) == prior.JobId).ToArray();
            }
            if (matches.Length == 0)
            {
                // A downstream job with "needs" may be absent from the jobs API
                // until its prerequisites finish. Only the pinned, verified run
                // can extend this wait. Never manufacture a job or a success.
                var phase = Text(run, "status");
                if (pending != null && phase is "queued" or "in_progress" &&
                    Timestamp(run, phase == "queued" && attempt == 1 ? "created_at" : "run_started_at") is { } since)
                    pending.Add(required.Name, new(pin.Run!.Value.ToString(CultureInfo.InvariantCulture),
                        attempt, phase == "queued", since));
                continue;
            }
            Wire.Require(matches.Length == 1, "Ambiguous Actions job name.");
            var job = matches[0];
            var url = Text(job, "check_run_url");
            var prefix = $"https://api.github.com/repos/{binding.Repository.FullName}/check-runs/";
            if (!url.StartsWith(prefix, StringComparison.Ordinal) ||
                !long.TryParse(url[prefix.Length..], NumberStyles.None, CultureInfo.InvariantCulture, out long checkId)
                || checkId < 1) throw new InvalidDataException("Untrusted Actions check URL.");
            var check = Get($"check-runs/{checkId}", ct);
            string checkedSha = Text(check, "head_sha");
            var jobAttempt = Field(job, "run_attempt").GetInt32();
            if (jobAttempt < attempt && !(prior is { JobState: "success" } &&
                prior.JobId == Id(job) && prior.CheckId == checkId)) continue;
            Wire.Require(Id(job, "run_id") == pin.Run && Text(job, "head_sha") == sha &&
                jobAttempt > 0 && jobAttempt <= attempt && Id(check) == checkId &&
                Id(Field(check, "app")) == wf.PublisherId && Text(check, "name") == required.Name &&
                Id(Field(check, "check_suite")) == Id(run, "check_suite_id") &&
                (checkedSha == sha || checkedSha == preview), "Untrusted GitHub Actions job.");
            var status = Text(job, "status");
            var workflowStatus = Text(run, "status") == "completed" ? Text(run, "conclusion") : "running";
            string jobStatus = status;
            if (Text(check, "status") != status) continue;
            if (status == "completed")
            {
                status = jobStatus = Text(job, "conclusion");
                if (status != Text(check, "conclusion")) continue;
                if (status == "success") status = workflowStatus;
            }
            else if (status is not ("pending" or "queued" or "waiting" or "requested" or "in_progress"))
                throw new InvalidDataException("Unknown Actions job state.");
            yield return new(required.Name, required.Publisher, required.Workflow,
                pin.Run!.Value.ToString(CultureInfo.InvariantCulture), jobAttempt, sha, baseSha, status, url)
            {
                QueuedAt = Timestamp(job, "created_at") ?? Timestamp(run, attempt == 1 ? "created_at" : "run_started_at"),
                StartedAt = jobStatus == "success" && status == "running" ?
                    Timestamp(run, "run_started_at") : Timestamp(job, "started_at"),
                Hosted = new(binding.Repository.Id, wf.Id, Id(job), checkId, trigger, sha,
                    checkedSha, preview, tree, attempt, workflowStatus, jobStatus)
            };
        }
    }
}
