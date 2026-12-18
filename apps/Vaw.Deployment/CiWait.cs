namespace Vaw.Deployment;

public sealed record CiWaitPolicy(int ProgressSeconds, int WarningSeconds, int MissingSeconds,
    int QueueSeconds, int RunSeconds, int UnavailableSeconds)
{
    public static CiWaitPolicy Default { get; } = new(1800, 3600, 900, 21600, 21600, 900);

    internal void Validate()
    {
        Wire.Require(ProgressSeconds > 0 && ProgressSeconds < WarningSeconds && WarningSeconds <= RunSeconds &&
            RunSeconds <= 86400 && MissingSeconds is >= 1 and <= 86400 && QueueSeconds is >= 1 and <= 86400 &&
            UnavailableSeconds is >= 1 and <= 86400, "Invalid CI wait policy.");
    }
}

public sealed record CiWaitObservation(string Member, string Check, string Kind, string Level,
    DateTimeOffset Since, DateTimeOffset ObservedAt, DateTimeOffset Deadline,
    string? Run, int? Attempt, DateTimeOffset? QueuedAt, DateTimeOffset? StartedAt);

// Keys identify a phase, member and check. Only a different provider run or attempt
// restarts the clock. A sibling's retry or a lost response must not reset it.
internal sealed class CiMonitor(State state, TimeProvider clock)
{
    public void Clear(string key)
    {
        if (state.CiWaits?.Remove(key) == true && state.CiWaits.Count == 0) state.CiWaits = null;
    }

    public Waiting ObserveWorkflow(Target member, string key, string check, PendingWorkflow workflow)
    {
        var previous = state.CiWaits?.GetValueOrDefault(key);
        if (previous?.Run == workflow.Run && previous.Attempt == workflow.Attempt &&
            previous.Kind is not ("workflow_running" or "workflow_queued"))
            return Observe(member, key, check, "missing");
        return Observe(member, key, check, workflow.Queued ? "workflow_queued" : "workflow_running", workflow: workflow);
    }

    public Waiting Observe(Target member, string key, string check, string kind, CheckRun? run = null,
        PendingWorkflow? workflow = null)
    {
        var limits = member.CiWait ?? CiWaitPolicy.Default;
        var now = clock.GetUtcNow();
        var waits = state.CiWaits ??= [];
        var last = waits.GetValueOrDefault(key);
        if (run != null && (run.Run != last?.Run || run.Attempt != last.Attempt)) last = null;
        if (workflow != null && (workflow.Run != last?.Run || workflow.Attempt != last.Attempt)) last = null;
        var started = last?.StartedAt ?? run?.StartedAt?.ToUniversalTime();
        var queued = last?.QueuedAt ?? run?.QueuedAt?.ToUniversalTime();
        if (kind == "running") started ??= now;
        if (kind == "queued") queued ??= now;
        var since = kind switch
        {
            "running" => started!.Value,
            "queued" => queued!.Value,
            "workflow_running" or "workflow_queued" => last?.Kind == kind && last.Since < workflow!.Since
                ? last.Since : workflow!.Since,
            _ => last?.Kind == kind ? last.Since : now
        };
        var seconds = kind switch
        {
            "running" or "workflow_running" => limits.RunSeconds,
            "queued" or "workflow_queued" => limits.QueueSeconds,
            "missing" => limits.MissingSeconds,
            "unavailable" => limits.UnavailableSeconds,
            _ => throw new InvalidDataException("Unknown CI wait reason.")
        };
        var deadline = since.AddSeconds(seconds);
        var elapsed = now - since;
        var level = now < last?.ObservedAt || now < since || now >= deadline ? "attention" :
            elapsed.TotalSeconds >= limits.WarningSeconds ? "warning" :
            elapsed.TotalSeconds >= limits.ProgressSeconds ? "progress" : "waiting";
        waits[key] = new(member.Id, check, kind, level, since, now, deadline,
            run?.Run ?? workflow?.Run ?? last?.Run, run?.Attempt ?? workflow?.Attempt ?? last?.Attempt, queued, started);
        var reason = $"{member.Id}/{check} {kind} ({level}, {Math.Max(0, (long)elapsed.TotalSeconds)}s).";
        if (level == "attention")
            return new Waiting("CI_ATTENTION", reason + " Inspect the provider and resume. No failure inferred.");

        // Poll less frequently during long builds. Never sleep through a reporting boundary.
        double next = level switch
        {
            "waiting" => Math.Min(60, limits.ProgressSeconds - elapsed.TotalSeconds),
            "progress" => Math.Min(120, limits.WarningSeconds - elapsed.TotalSeconds),
            _ => 300
        };
        var poll = now.AddSeconds(Math.Min(next, (deadline - now).TotalSeconds));
        if (state.NextCiPollAt == null || poll < state.NextCiPollAt) state.NextCiPollAt = poll;
        return new Waiting("CI_PENDING", reason);
    }

    public static void RequireGreen(List<Waiting> issues)
    {
        if (issues.Count == 0) return;
        string status = issues.Any(x => x.Status == "CI_FAILED") ? "CI_FAILED" :
            issues.Any(x => x.Status == "CI_ATTENTION") ? "CI_ATTENTION" : "CI_PENDING";
        throw new Waiting(status, string.Join(", ", issues.Select(x => x.Message)));
    }
}
