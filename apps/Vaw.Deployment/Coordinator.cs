namespace Vaw.Deployment;

// The installation has positively identified a missing integrated build input.
// Invalid inputs, process errors and uncertain effects must not use this route.
internal sealed class IntegratedBuildPending(string member, string commit, string tree) : Exception
{
    internal string Member => member;
    internal string Commit => commit;
    internal string Tree => tree;
}

public sealed class Coordinator(Store files, string governance, IEffects effects, Action<string>? checkpoint = null,
    TimeProvider? timeProvider = null)
{
    readonly TimeProvider clock = timeProvider ?? TimeProvider.System;

    public State? Status(string key) => new Journal(files, governance, key).Latest;

    // Optional host loop. Sleep outside the writer lease and keep the reservation.
    // A concurrent decision invalidates the digest before any resumed operation.
    public async Task<State> WaitForCiAsync(Policy policy, Request request, CancellationToken cancellationToken,
        IProgress<State>? progress = null)
    {
        var book = new Journal(files, governance, request.Key);
        var state = book.Latest ?? throw new InvalidDataException("Unknown deployment attempt.");
        Wire.Require(Wire.Hash(state.Request) == Wire.Hash(request) && Wire.Hash(policy) == request.PolicyHash,
            "Cannot change a saved attempt.");
        while (state.Status == "CI_PENDING" && state.NextCiPollAt is { } next)
        {
            progress?.Report(state);
            var delay = next - clock.GetUtcNow();
            if (delay > TimeSpan.Zero) await Task.Delay(delay, clock, cancellationToken).ConfigureAwait(false);
            cancellationToken.ThrowIfCancellationRequested();
            state = Execute(policy, request, "resume", book.Previous);
            if (state.Status != "CI_PENDING") break;
            book = new Journal(files, governance, request.Key);
            Wire.Require(Wire.Hash(book.Latest) == Wire.Hash(state), "CI wait changed during polling.");
        }
        return state;
    }

    public State Execute(Policy policy, Request request, string action, string? expectedDigest = null)
    {
        Wire.Require(action is "run" or "resume" or "retry" or "abort" or "rollback" or "supersede",
            "Unsupported deployment action.");
        using var lease = new Writer(files);
        Admission.Validate(policy, request, files);
        var book = new Journal(files, governance, request.Key);
        Wire.Require(expectedDigest == null || expectedDigest == book.Previous &&
            (Wire.Digest(expectedDigest) || action == "run" && book.Latest == null && expectedDigest == ""),
            "Stale deployment preview. Refresh before dispatch.");
        effects.Guard(policy, request, action);
        var order = Admission.Order(policy);
        var publishing = order.Where(m => m.RetainRelease == null).ToArray();
        var retained = order.Where(m => m.RetainRelease != null).ToArray();
        var state = book.Latest;
        if (state == null)
        {
            Wire.Require(action == "run", "Unknown deployment attempt.");
            if (request.Supersedes != null)
            {
                var predecessor = Status(request.Supersedes);
                Wire.Require(predecessor?.Status == "SUPERSEDED", "Predecessor still active.");
            }
            var prior = effects.Selected();
            Wire.Require(prior.Generation == request.ExpectedGeneration && prior.Snapshot.Scope == policy.Scope &&
                prior.Snapshot.Identity == request.PreviousSnapshot && !effects.BarrierClosed(),
                "Selection or admission changed.");
            effects.CheckRecoverable(prior);
            effects.VerifyActivation(prior);
            var current = order.ToDictionary(m => m.Id, effects.CurrentRelease);
            foreach (var m in order)
            {
                var previous = prior.Snapshot.Packages[m.Id];
                Wire.Require(current[m.Id]?.Digest == previous.Digest && current[m.Id]?.Target == previous.Commit,
                    $"Previous release of {m.Id} differs from the selected snapshot.");
            }
            state = new State { Policy = policy, Request = request, Prior = prior, PreviousReleases = current };
        }
        Wire.Require(Wire.Hash(state.Request) == Wire.Hash(request) && Wire.Hash(state.Policy) == request.PolicyHash,
            "Cannot change a saved attempt.");
        // A terminal delivery requires a fresh, generation-bound rollback.
        // Never treat an old preview or a repeated CI command as a new grant.
        if (state.Terminal && !(action == "rollback" && state.Status == "COMPLETED"))
        {
            book.Release(lease);
            return state;
        }
        if (state.Status == "BUILD_PENDING")
            Wire.Require(action is "resume" or "rollback", "Resume or roll back the existing integrated build wait.");
        if (action == "retry")
        {
            Wire.Require(state.Status == "CI_FAILED" && !state.Recovering &&
                state.Retries < policy.MaxRetries, "Retry limit or state prevents another attempt.");
            state.Retries++;
        }
        state.NextCiPollAt = null;
        var monitor = new CiMonitor(state, clock);
        if (action is "abort" or "supersede")
            Wire.Require((state.Intent == null || state.Intent.StartsWith("qualify-candidate/")) &&
                !state.Recovering && !state.Receipts.Keys.Any(k =>
                k.StartsWith("push/") || k.StartsWith("merge/") || k.StartsWith("publish/")),
                "Delivery effects must be reconciled before cancellation.");
        if (state.Recovering) Wire.Require(action is "rollback" or "resume", "Recovery must finish first.");
        if (state.Status == "COMPLETED" && action == "rollback")
        {
            var current = effects.Selected();
            Wire.Require(current.Snapshot.Identity == state.Target.Identity && current.Generation == state.SelectedGeneration,
                "Refuse rollback of a superseded generation.");
        }

        void Fence(string op)
        {
            lease.Guard();
            Admission.Validate(policy, request, files);
            effects.Guard(policy, request, op);
            if (op.StartsWith("recover/") && op is not ("recover/close" or "recover/open" or "recover/preflight"))
                Wire.Require(effects.BarrierClosed(), "Recovery barrier was opened externally.");
            lease.Guard();
        }
        void Save(string label)
        {
            checkpoint?.Invoke("before-record/" + label);
            book.Append(lease, state, label);
            checkpoint?.Invoke("after-record/" + label);
        }
        void Phase(string name)
        {
            state.Phase = name;
            checkpoint?.Invoke("phase/" + name);
        }
        void End(string status, string? reason = null)
        {
            if (status != "CI_PENDING") state.NextCiPollAt = null;
            if (state.Recovering || status is "COMPLETED" or "ABORTED" or "SUPERSEDED") state.CiWaits = null;
            state.Status = status;
            state.Error = reason;
            Save(status);
            if (state.Terminal) book.Release(lease);
        }
        void Effect(string name, Func<string> applyAndObserve)
        {
            if (state.Receipts.ContainsKey(name)) return;
            Fence(name);
            Wire.Require(state.Intent == null || state.Intent == name, "Reconcile the pending operation first.");
            state.Intent = name;
            Save("intent/" + name);
            checkpoint?.Invoke("before/" + name);
            Fence(name);
            string receipt = applyAndObserve();
            checkpoint?.Invoke("after/" + name);
            lease.Guard();
            state.Receipts.Add(name, receipt);
            state.Intent = null;
            Save("confirmed/" + name);
        }
        Source Input(Target m) => request.Sources.Single(a => a.Id == m.Id);
        Release VerifyRetention(Target m)
        {
            var pin = m.RetainRelease!;
            var package = state.Prior.Snapshot.Packages[m.Id];
            var current = effects.CurrentRelease(m) ?? throw new InvalidDataException("Missing release for " + m.Id);
            var assets = package.Builds.SelectMany(b => b.Artifacts).ToArray();
            Wire.Require(current.Visibility == "published" && current.Id == pin.Id && current.Tag == pin.Tag &&
                current.Target == pin.Commit && package.Commit == pin.Commit &&
                current.Version == pin.Version && package.Version == pin.Version && current.Digest == package.Digest &&
                current.Assets.Count == assets.Length && assets.All(f =>
                    current.Assets.GetValueOrDefault(Path.GetFileName(f.Path)) == f.Sha256) &&
                Wire.Hash(current) == Wire.Hash(state.PreviousReleases[m.Id]),
                "Retained release changed for " + m.Id);
            return current;
        }
        void SourceGuard(Target m)
        {
            Wire.Require(effects.Git(m).ResolveSource(m.SourceBranch) == Input(m).Head,
                $"Selected branch moved for {m.Id}.");
        }
        void Qualify(Target m, Package package, bool integrated, Dictionary<string, Package> products)
        {
            var plan = state.Plans[m.Id];
            var commit = integrated ? plan.IntegratedSha : plan.SourceSha;
            var tree = plan.TreeSha;
            if (m.RetainRelease != null)
            {
                // CI checks today's base. The selected package still belongs to its original tagged tree.
                var prior = state.Prior.Snapshot.Packages[m.Id];
                Wire.Require(Wire.Hash(package) == Wire.Hash(prior), "Retained package changed for " + m.Id);
                commit = prior.Commit;
                tree = prior.Tree;
            }
            Wire.Require(effects is not IStagedDelivery || m.DependsOn.Length == 0 ||
                package.Builds.All(b => b.Resolved != null), "Missing effective dependency evidence for " + m.Id);
            Admission.Qualify(m, package, commit, tree, Input(m).Version, products, files);
        }
        void CheckGraph(Dictionary<string, Package> products, bool integrated)
        {
            foreach (var m in order)
            {
                SourceGuard(m);
                Qualify(m, products[m.Id], integrated, products);
            }
        }
        void Build(bool integrated)
        {
            var products = integrated ? state.Integrated : state.Candidates;
            var phase = integrated ? "integrated" : "candidate";
            foreach (var m in order)
            {
                var id = m.Id;
                var plan = state.Plans[id];
                Effect($"qualify-{phase}/{id}", () =>
                {
                    SourceGuard(m);
                    Package pack;
                    try
                    {
                        pack = m.RetainRelease == null ? effects.Build(m, plan, integrated, products)
                            : state.Prior.Snapshot.Packages[id];
                    }
                    catch (IntegratedBuildPending wait)
                    {
                        Wire.Require(integrated && wait.Member == id && wait.Commit == plan.IntegratedSha &&
                            wait.Tree == plan.TreeSha && state.Intent == "qualify-integrated/" + id &&
                            !products.ContainsKey(id), "Unbound integrated build wait.");
                        // The hook returned before writing any output. Keep every confirmed
                        // merge and earlier build receipt, but no outstanding mutation.
                        Fence(state.Intent!);
                        state.Intent = null;
                        throw new Waiting("BUILD_PENDING",
                            $"Waiting for integrated artifacts of {id} at {plan.IntegratedSha} (tree {plan.TreeSha}).");
                    }
                    Qualify(m, pack, integrated, products);
                    products[id] = pack;
                    return Wire.Hash(pack);
                });
            }
            CheckGraph(products, integrated);
        }
        CheckRun[] Checks(Target m, bool integrated, IReadOnlyDictionary<string, CheckRun[]> completed)
        {
            if (m.Checks.Length == 0) return [];
            var plan = state.Plans[m.Id];
            var prefix = integrated ? "post" : "pre";
            string scope = $"{prefix}/{m.Id}";
            string key = $"{scope}/{state.Retries}";
            // The request timeout bounds one cooperative provider call, never a queued job or build.
            using var call = new CancellationTokenSource(TimeSpan.FromSeconds(policy.TimeoutSeconds), clock);
            CheckRun[] runs;
            Dictionary<string, PendingWorkflow> pending = [];
            try
            {
                Fence("ci/" + key);
                var pull = state.Pulls.GetValueOrDefault(m.Id);
                var previous = state.Checks.GetValueOrDefault($"{scope}/{state.Retries-1}");
                runs = effects is IPhaseChecks phased
                    ? phased.ChecksWithDependencies(m, plan, state.Retries, integrated, call.Token, pull, previous, completed, pending)
                    : effects.Checks(m, plan, state.Retries, integrated, call.Token, pull, previous);
                call.Token.ThrowIfCancellationRequested();
                monitor.Clear(scope + "/provider");
            }
            catch (Exception e) when (e is TimeoutException or RetryLater ||
                e is OperationCanceledException && call.IsCancellationRequested)
            {
                throw monitor.Observe(m, scope + "/provider", "provider", "unavailable");
            }
            Wire.Require(runs.All(run => m.Checks.Any(c=>c.Name==run.Name)) &&
                runs.Select(x=>x.Name).Distinct().Count()==runs.Length, "Unexpected or duplicate CI result.");
            var digest = Wire.Hash(runs);
            state.Checks.TryGetValue(key, out var recorded);
            if (recorded == null || Wire.Hash(recorded) != digest)
            {
                state.Checks[key] = runs;
                Save("checks/" + key);
            }
            List<Waiting> issues = [];
            for (int i = 0; i < m.Checks.Length; i++)
            {
                var expected = m.Checks[i];
                var waitKey = $"{scope}/{i}";
                var run = runs.SingleOrDefault(x => x.Name == expected.Name);
                if (run == null)
                {
                    if (effects is IPhaseChecks gates && gates.Deferred(m, expected, runs))
                    {
                        monitor.Clear(waitKey);
                        continue;
                    }
                    var priorJob = recorded?.SingleOrDefault(c => c.Name == expected.Name);
                    if (priorJob == null && pending.TryGetValue(expected.Name, out var workflow))
                        issues.Add(monitor.ObserveWorkflow(m, waitKey, expected.Name, workflow));
                    else issues.Add(monitor.Observe(m, waitKey, expected.Name, "missing", priorJob));
                    continue;
                }
                Wire.Require(run.Publisher == expected.Publisher && run.Workflow == expected.Workflow &&
                    run.Head == (integrated ? plan.IntegratedSha : plan.SourceSha) && run.Base == plan.BaseSha &&
                    run.Attempt >= 1 && !string.IsNullOrWhiteSpace(run.Run) && !string.IsNullOrWhiteSpace(run.Evidence),
                    $"Stale or untrusted CI result for {m.Id}.");
                if (state.Retries > 0 && state.Checks.TryGetValue($"{prefix}/{m.Id}/{state.Retries-1}",out var earlier))
                {
                    var former=earlier.FirstOrDefault(x=>x.Name==expected.Name);
                    if (former != null && former.State!="success" && !former.Running && !former.Queued)
                    {
                        // A partial workflow rerun retains the earlier successful jobs.
                        bool retained = former.Hosted is { JobState: "success" } prior &&
                            run.Hosted is { JobState: "success" } fresh && fresh.RunAttempt > prior.RunAttempt &&
                            fresh.JobId == prior.JobId && fresh.CheckId == prior.CheckId;
                        Wire.Require(former.Run!=run.Run || run.Attempt>former.Attempt || retained, "Stale CI retry.");
                    }
                }
                if (run.Queued)
                    issues.Add(monitor.Observe(m, waitKey, run.Name, "queued", run));
                else if (run.Running)
                    issues.Add(monitor.Observe(m, waitKey, run.Name, "running", run));
                else
                {
                    monitor.Clear(waitKey);
                    if (run.State != "success")
                        issues.Add(new Waiting("CI_FAILED", $"{m.Id}/{run.Name} is {run.State}."));
                }
            }
            CiMonitor.RequireGreen(issues);
            return runs;
        }
        void CheckAll(bool integrated, Target? through = null)
        {
            List<Waiting> pending = [];
            Dictionary<string, CheckRun[]> completed = [];
            HashSet<string> required = [];
            if (through != null)
            {
                required.Add(through.Id);
                foreach (var m in order.Reverse())
                    if (required.Contains(m.Id)) required.UnionWith(m.DependsOn);
            }
            foreach (var m in order)
            {
                // Do not start a consumer clock or reuse yesterday's green observation for a missing producer.
                if (through != null && !required.Contains(m.Id) || !m.DependsOn.All(completed.ContainsKey)) continue;
                try { completed.Add(m.Id, Checks(m, integrated, completed)); }
                catch (Waiting issue) { pending.Add(issue); }
            }
            CiMonitor.RequireGreen(pending);
        }
        void VerifyRef(Target member, bool integrated)
        {
            var p = state.Plans[member.Id];
            var obs = effects.Git(member).Observe(p);
            Wire.Require(!obs.Reverted && (integrated ? obs.Integrated && obs.BaseTip == p.IntegratedSha :
                obs.BaseTip == p.BaseSha) && (p.SourceSha == p.BaseSha || obs.TopicTip == p.SourceSha),
                "Unexpected remote state for " + member.Id);
        }
        GitPlan ConfirmHosted(Target member, IHostedRepository hosted, GitPlan prepared, string observed)
        {
            if (prepared.SourceSha != prepared.BaseSha)
                Wire.Require(state.Pulls.TryGetValue(member.Id, out var expected) &&
                    hosted.InspectPull(prepared) == (expected with { State = "merged" }), "Unexpected hosted PR.");
            var actual = hosted.ConfirmIntegration(prepared, observed);
            Wire.Require(Wire.Commit(observed) && actual.IntegratedSha == observed &&
                actual.IntegratedCommits.All(Wire.Commit) &&
                (prepared.SourceSha == prepared.BaseSha || actual.IntegratedCommits.LastOrDefault() == observed) &&
                Wire.Hash(actual with { IntegratedSha = prepared.IntegratedSha,
                    IntegratedCommits = prepared.IntegratedCommits }) == Wire.Hash(prepared),
                "Hosted merge changed the admitted inputs, strategy or tree.");
            if (state.Receipts.TryGetValue("merge/" + member.Id, out var pinned))
                Wire.Require(pinned == observed, "Confirmed remote commit moved.");
            state.Plans[member.Id] = actual;
            return actual;
        }
        Selection Select(Snapshot desired, long expected, string actionKey)
        {
            var now = effects.Selected();
            if (now.Snapshot.Identity != desired.Identity)
            {
                Wire.Require(now.Generation == expected &&
                    now.Snapshot.Identity == (state.Recovering ? state.Target.Identity : state.Prior.Snapshot.Identity),
                    "Unexpected active generation.");
                effects.Select(expected, desired);
                now = effects.Selected();
            }
            Wire.Require(now.Generation == expected + 1 && now.Snapshot.Identity == desired.Identity,
                $"Selection mismatch during {actionKey}.");
            return now;
        }
        void Barrier(bool closed, string phase)
        {
            Effect(phase + (closed ? "/close" : "/open"), () =>
            {
                if (effects.BarrierClosed() != closed) effects.SetBarrier(closed);
                Wire.Require(effects.BarrierClosed() == closed, "Consumption barrier failed.");
                return closed ? "closed" : "open";
            });
        }
        void Propagate(Selection desired, string phase)
        {
            Wire.Require(effects.BarrierClosed() || state.Receipts.ContainsKey(phase + "/open") ||
                state.Intent == phase + "/open", "Consumer barrier is open.");
            foreach (var consumer in policy.Consumers.OrderBy(c => c.Products.Max(id => Array.FindIndex(order, m => m.Id == id))))
            {
                Effect($"{phase}/adopt/{consumer.Id}", () =>
                {
                    if (!effects.Using(consumer, desired)) effects.Adopt(consumer, desired);
                    Wire.Require(effects.Using(consumer, desired), $"Adoption mismatch for {consumer.Id}.");
                    return state.Adoption[consumer.Id] = desired.Snapshot.Identity;
                });
            }
            effects.VerifyActivation(desired);
            Wire.Require(policy.Consumers.All(c => effects.Using(c, desired)), "Effective consumer set differs.");
        }

        book.Reserve(lease, state);
        if (action is "abort" or "supersede")
        {
            // Only local qualification can still be pending here. Keep its
            // proof in the attempt archive. Nothing was sent to a destination.
            state.Intent = null;
            End(action == "abort" ? "ABORTED" : "SUPERSEDED");
            return state;
        }
        if (action == "rollback") state.Recovering = true;
        state.Error = null;
        state.Status = state.Recovering ? "ROLLING_BACK" : state.Intent == null ? "RUNNING" : "RECONCILING";
        Save(state.Status);
        try
        {
            if (state.Recovering)
            {
                Phase("RECOVERY");
                Fence("recover/preflight");
                effects.CheckRecoverable(state.Prior);
                // A lost acknowledgement may have left the last effect applied.
                // Keep the original intent in history. Reconcile actual destinations even without a receipt.
                if (state.Intent != null && !state.Intent.StartsWith("recover/"))
                {
                    var outstanding = state.Intent;
                    state.Intent = null;
                    Save("recover-observe/" + outstanding);
                }
                var live = effects.Selected();
                Wire.Require(live.Snapshot.Identity == state.Prior.Snapshot.Identity &&
                        (live.Generation == state.Prior.Generation || live.Generation == state.Prior.Generation + 2) ||
                    live.Generation == state.Prior.Generation + 1 && live.Snapshot.Identity == state.Target.Identity,
                    "Rollback would displace a different generation.");
                Barrier(true, "recover");
                Wire.Require(effects.BarrierClosed() || state.Intent == "recover/open" ||
                    state.Receipts.ContainsKey("recover/open"), "Recovery barrier was opened externally.");
                void CheckRestoration(Target member, Package candidate)
                {
                    if (effects is IStagedDelivery hosted)
                        hosted.VerifyRecovered(member, candidate, state.PreviousReleases[member.Id],
                            state.Drafts?.ContainsKey(member.Id) == true ||
                            state.Receipts.ContainsKey("publish/" + member.Id));
                }
                foreach (var m in order.Reverse())
                {
                    if (m.RetainRelease != null) continue;
                    if (state.Integrated.TryGetValue(m.Id, out var package))
                    {
                        Effect("recover/release/" + m.Id, () =>
                        {
                            var previous = state.PreviousReleases[m.Id];
                            effects.RestoreRelease(m, package, previous);
                            CheckRestoration(m, package);
                            Wire.Require(Wire.Hash(effects.CurrentRelease(m)) == Wire.Hash(previous),
                                "Unconfirmed restoration of " + m.Id);
                            return Wire.Hash(previous);
                        });
                    }
                    if (!state.Plans.TryGetValue(m.Id, out var plan)) continue;
                    var git = effects.Git(m);
                    Effect("recover/git/" + m.Id, () =>
                    {
                        var observed = git.Observe(plan);
                        Wire.Require(observed.Integrated || !state.Receipts.ContainsKey("merge/" + m.Id),
                            "Confirmed integration disappeared for " + m.Id);
                        if (!observed.Integrated && git is IHostedRepository pending && plan.SourceSha != plan.BaseSha)
                            pending.CloseUnmerged(plan, state.Pulls.GetValueOrDefault(m.Id));
                        if (observed.Integrated && !observed.Reverted && plan.SourceSha != plan.BaseSha)
                        {
                            if (git is IHostedRepository hosted)
                            {
                                plan = ConfirmHosted(m, hosted, plan, observed.BaseTip);
                                Save("reconciled/merge/" + m.Id);
                            }
                            git.Rollback(plan);
                        }
                        var after = git.Observe(plan);
                        Wire.Require(!observed.Integrated && !after.Integrated ||
                            after.Integrated && (plan.SourceSha == plan.BaseSha || git.VerifyRecovered(plan)),
                            "Delivery effects still present.");
                        return state.Reversions[m.Id] = after.RevertSha ?? after.BaseTip;
                    });
                }
                Effect("recover/select", () =>
                {
                    var selected = effects.Selected();
                    if (selected.Generation != state.Prior.Generation)
                        selected = Select(state.Prior.Snapshot, state.Prior.Generation + 1, "recovery");
                    Wire.Require(selected.Snapshot.Identity == state.Prior.Snapshot.Identity, "Prior snapshot missing.");
                    state.SelectedGeneration = selected.Generation;
                    return Wire.Hash(selected);
                });
                var recovered = effects.Selected();
                Wire.Require(recovered.Snapshot.Identity == state.Prior.Snapshot.Identity &&
                    recovered.Generation == state.SelectedGeneration, "Recovery selection drift.");
                Propagate(recovered, "recover");
                foreach (var m in order)
                {
                    Wire.Require(Wire.Hash(effects.CurrentRelease(m)) == Wire.Hash(state.PreviousReleases[m.Id]),
                        "Release drift after recovery.");
                    if (m.RetainRelease != null) VerifyRetention(m);
                    else if (state.Integrated.TryGetValue(m.Id, out var candidate)) CheckRestoration(m, candidate);
                    if (state.Plans.TryGetValue(m.Id, out var plan))
                    {
                        var git = effects.Git(m);
                        if (plan.BaseSha == plan.SourceSha)
                        {
                            if (git is IHostedRepository) VerifyRef(m, true);
                            continue;
                        }
                        var observed = git.Observe(plan);
                        if (git is IHostedRepository remote && !observed.Integrated)
                        {
                            Pull? closed = state.Pulls.TryGetValue(m.Id, out var priorPull)
                                ? priorPull with { State = "closed" } : null;
                            Wire.Require(remote.InspectPull(plan) == closed && observed.BaseTip == plan.BaseSha,
                                "Hosted pull request or base changed during recovery.");
                        }
                        Wire.Require(!observed.Integrated && !state.Receipts.ContainsKey("merge/" + m.Id) ||
                            observed.Integrated && effects.Git(m).VerifyRecovered(plan),
                            "Unverified Git compensation.");
                    }
                }
                Barrier(false, "recover");
                Wire.Require(!effects.BarrierClosed(), "Recovery barrier did not open.");
                End("ROLLED_BACK");
                return state;
            }

            Phase("PREFLIGHT");
            effects.CheckRecoverable(state.Prior);
            foreach (var m in retained) VerifyRetention(m);
            foreach (var m in order)
            {
                var input = Input(m);
                SourceGuard(m);
                if (state.Plans.ContainsKey(m.Id)) continue;
                if (m.RetainRelease == null)
                    Wire.Require(effects.FindRelease(m, input.Version) == null, "Version collision.");
                var plan = effects.Git(m).Prepare(m.BaseBranch, input.Topic, input.Head, m.MergeMethod,
                    $"{policy.Scope}/{request.Key}/{m.Id}");
                Wire.Require(plan.SourceSha == input.Head && plan.BaseSha == input.Base &&
                    Wire.Commit(plan.TreeSha) && Wire.Commit(plan.IntegratedSha), "Source, base or prepared result changed.");
                state.Plans.Add(m.Id, plan);
                Save("planned/" + m.Id);
            }
            Phase("QUALIFICATION");
            Build(false);
            Phase("PULL_REQUESTS");
            foreach (var m in order)
            {
                var plan = state.Plans[m.Id];
                if (plan.SourceSha == plan.BaseSha) continue;
                Effect("push/" + m.Id, () =>
                {
                    var h = effects.Git(m).Push(plan);
                    Wire.Require(h == plan.SourceSha && effects.Git(m).Observe(plan).Pushed, "Push identity mismatch.");
                    return h;
                });
                Effect("pr/" + m.Id, () =>
                {
                    var pr = effects.EnsurePull(m, plan);
                    var observed = effects.InspectPull(m, plan);
                    Wire.Require(pr.Head == plan.SourceSha && pr.Base == plan.BaseSha && observed != null &&
                        (observed with { State = pr.State }) == pr, "Missing or stale PR receipt.");
                    state.Pulls[m.Id] = pr;
                    return pr.Number;
                });
            }
            void Ready(Target m)
            {
                var plan = state.Plans[m.Id];
                if (plan.SourceSha == plan.BaseSha) return;
                var pr = effects.InspectPull(m, plan);
                Wire.Require(pr != null && pr.Head == plan.SourceSha && pr.Base == plan.BaseSha &&
                    pr.Number == state.Pulls[m.Id].Number, "PR admission changed.");
                if (pr!.State == "pending") throw new Waiting("PR_PENDING", $"Waiting for review of {m.Id}.");
                Wire.Require(pr.State is "ready" or "merged", "PR admission changed.");
            }
            Phase("CI_PENDING");
            CheckAll(false);
            foreach (var m in order) Ready(m);
            Phase("INTEGRATION");
            foreach (var m in order)
            {
                var plan = state.Plans[m.Id];
                if (m.RetainRelease != null)
                {
                    VerifyRef(m, true);
                    continue;
                }
                Effect("merge/" + m.Id, () =>
                {
                    CheckGraph(state.Candidates, false);
                    CheckAll(false, m);
                    // A nested CI query has its own operation guard. Reacquire the
                    // enclosing effect's authority before proceeding past it.
                    Fence("merge/" + m.Id);
                    Ready(m);
                    var git = effects.Git(m);
                    var actual = git.Observe(plan);
                    string observed = actual.BaseTip;
                    if (!actual.Integrated && plan.SourceSha != plan.BaseSha)
                    {
                        VerifyRef(m, false);
                        observed = git.Integrate(plan);
                    }
                    if (git is IHostedRepository hosted)
                        plan = ConfirmHosted(m, hosted, plan, observed);
                    else Wire.Require(observed == plan.IntegratedSha, "Merge produced different content.");
                    VerifyRef(m, true);
                    return plan.IntegratedSha;
                });
            }
            Phase("INTEGRATED_QUALIFICATION");
            foreach (var m in order) VerifyRef(m, true);
            Build(true);
            CheckAll(true);
            var snapshot = state.Target;
            Phase("AWAITING_APPROVAL");
            void Permit()
            {
                var a = effects.GetApproval(snapshot);
                if (a == null) throw new Waiting("AWAITING_APPROVAL", "Exact snapshot approval is required.");
                Wire.Require(a.Attempt == request.Key && a.Snapshot == snapshot.Identity && a.Policy == request.PolicyHash &&
                    a.Scope == policy.Scope && !string.IsNullOrWhiteSpace(a.Authority) &&
                    (state.Approval == null || state.Approval == a), "Approval identity mismatch.");
                state.Approval = a;
            }
            Permit();
            void CheckAssets(Target m, Release release)
            {
                var p = state.Integrated[m.Id];
                var expected = p.Builds.SelectMany(b => b.Artifacts)
                    .ToDictionary(a => Path.GetFileName(a.Path), a => a.Sha256);
                Wire.Require(release.Version == p.Version && release.Target == p.Commit && release.Digest == p.Digest &&
                    !string.IsNullOrEmpty(release.Tag) && !string.IsNullOrEmpty(release.Id) &&
                    Wire.Same(expected.Keys, release.Assets.Keys) && release.Assets.All(a => expected[a.Key] == a.Value),
                    $"Remote package mismatch for {m.Id}.");
            }
            void VerifyPreparedSet()
            {
                foreach (var m in retained) VerifyRetention(m);
                if (effects is not IStagedDelivery staged) return;
                foreach (var member in publishing)
                {
                    var draft = state.Drafts![member.Id];
                    var observed = staged.VerifyPrepared(member, state.Integrated[member.Id]);
                    CheckAssets(member, observed);
                    var promoted = state.Receipts.ContainsKey("publish/" + member.Id);
                    if (promoted) ValidateRelease(member);
                    Wire.Require(observed.Id == draft.Id && observed.Tag == draft.Tag &&
                        (observed.Visibility == "draft" && !promoted || observed.Visibility == "published" &&
                            (promoted || state.Intent == "publish/" + member.Id)),
                        "Unexpected release identity or visibility during promotion.");
                }
            }
            if (effects is IStagedDelivery staging)
            {
                Phase("PREPARE_RELEASES");
                state.Drafts ??= [];
                foreach (var m in publishing)
                {
                    Effect("stage/" + m.Id, () =>
                    {
                        Permit();
                        VerifyRef(m, true);
                        foreach (var prior in retained) VerifyRetention(prior);
                        CheckGraph(state.Integrated, true);
                        var draft = staging.Prepare(m, state.Integrated[m.Id]);
                        CheckAssets(m, draft);
                        Wire.Require(draft.Visibility == "draft", "Release visible before workspace verification.");
                        state.Drafts[m.Id] = draft;
                        return Wire.Hash(draft);
                    });
                }
                Phase("VERIFY_RELEASES");
                VerifyPreparedSet();
                Save("verified/release-set");
            }
            Phase("PUBLICATION");
            void ValidateRelease(Target m)
            {
                if (m.RetainRelease != null)
                {
                    state.Releases[m.Id] = VerifyRetention(m);
                    return;
                }
                var p = state.Integrated[m.Id];
                var release = effects.FindRelease(m, p.Version) ?? throw new Uncertain("Release not visible.");
                CheckAssets(m, release);
                Wire.Require(release.Visibility == "published" &&
                    (state.Drafts == null || release.Id == state.Drafts[m.Id].Id && release.Tag == state.Drafts[m.Id].Tag) &&
                    Wire.Hash(effects.CurrentRelease(m)) == Wire.Hash(release), "Published contents differ.");
                state.Releases[m.Id] = release;
            }
            foreach (var m in publishing)
            {
                Effect("publish/" + m.Id, () =>
                {
                    Permit();
                    CheckGraph(state.Integrated, true);
                    foreach (var t in order) VerifyRef(t, true);
                    CheckAll(true);
                    Fence("publish/" + m.Id);
                    VerifyPreparedSet();
                    effects.Publish(m, state.Integrated[m.Id]);
                    ValidateRelease(m);
                    return Wire.Hash(state.Releases[m.Id]);
                });
            }
            Phase("BASELINE_ACTIVATION");
            foreach (var m in order) ValidateRelease(m);
            Barrier(true, "promote");
            Effect("promote/select", () =>
            {
                Permit();
                Wire.Require(effects.BarrierClosed(), "Consumption barrier required.");
                CheckAll(true);
                Fence("promote/select");
                foreach (var m in order)
                {
                    VerifyRef(m,true);
                    ValidateRelease(m);
                }
                var next = Select(snapshot, state.Prior.Generation, "activation");
                state.SelectedGeneration = next.Generation;
                return Wire.Hash(next);
            });
            var target = effects.Selected();
            Wire.Require(target.Generation == state.SelectedGeneration && target.Snapshot.Identity == snapshot.Identity,
                "Unexpected active snapshot.");
            Phase("PROPAGATION");
            Propagate(target, "promote");
            Phase("FINAL_VERIFICATION");
            Permit();
            CheckAll(true);
            CheckGraph(state.Integrated, true);
            foreach (var m in order)
            {
                VerifyRef(m, true);
                ValidateRelease(m);
            }
            Wire.Require(Wire.Hash(effects.Selected()) == Wire.Hash(target) &&
                policy.Consumers.All(c=>effects.Using(c,target)), "Selection changed during verification.");
            Barrier(false, "promote");
            Wire.Require(!effects.BarrierClosed(), "Consumption barrier did not open.");
            End("COMPLETED");
        }
        catch (Waiting w) { End(state.Recovering ? "RECOVERY_REQUIRED" : w.Status, w.Message); }
        catch (RetryLater e) { End(state.Recovering ? "RECOVERY_REQUIRED" : "INTERRUPTED", e.Message); }
        catch (Exception e) when (e is InvalidDataException or InvalidOperationException or IOException or
            UnauthorizedAccessException or Uncertain or TimeoutException or System.Text.Json.JsonException or
            FormatException or KeyNotFoundException or OverflowException)
        {
            bool externallyVisible = state.Receipts.Keys.Any(key => key.StartsWith("merge/") ||
                key.StartsWith("publish/") || key.StartsWith("promote/"));
            End(state.Recovering || externallyVisible || e is Uncertain || state.Intent != null
                ? "RECOVERY_REQUIRED" : "BLOCKED", e.Message);
        }
        return state;
    }
}
