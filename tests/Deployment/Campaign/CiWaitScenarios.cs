using Vaw.Deployment;
using static Campaign.Matrix;

namespace Campaign;

internal static class CiWaitScenarios
{
    sealed class Clock : TimeProvider
    {
        public DateTimeOffset Now = new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
        public override DateTimeOffset GetUtcNow() => Now;
    }

    public static void Run(Store store, string id, Policy policy, Request request)
    {
        var clock = new Clock();
        var origin = clock.Now;
        string response = "in_progress";
        if (id == "K06")
        {
            var modified = policy.Members.Select(m => m.Id != "inspector" ? m : m with
            {
                CiWait = new(10, 20, 5, 40, 60, 5),
                Checks = [.. m.Checks, new("docs", "lab-ci", "verify-docs")]
            }).ToArray();
            policy = policy with { Members = modified };
            request = request with { PolicyHash = Wire.Hash(policy) };
            store.Put("policy.json", policy, true);
            store.Put("request.json", request, true);
        }
        Check(Wire.Hash(store.Read<Policy>("policy.json")) == request.PolicyHash, "policy round trip");
        Check((id == "K06") == System.Text.Encoding.UTF8.GetString(Wire.Bytes(policy)).Contains("\"ciWait\""),
            "legacy policy bytes");
        var simulator = new Simulator(store, policy, request, "", _ => { })
        {
            CheckResponse = (member, integrated, results) =>
            {
                if (member.Id != "inspector" || integrated != (id == "K05")) return results;
                if (response == "missing") return [];
                if (response == "offline") throw new TimeoutException();
                if (response == "retry-docs")
                    return results.Select(r => r.Name == "build"
                        ? r with { Attempt = 1, State = "running", Evidence = "original-build" } : r).ToArray();
                if (response == "success") return results;
                return results.Select(r => r with
                {
                    State = r.Name == "docs" && response == "mixed" ? "failed" :
                        response == "mixed" ? "running" : response,
                    StartedAt = id == "K02" && response == "running" ? origin.AddHours(5) : null
                }).ToArray();
            }
        };

        // Reopen the actual journal on each observation, as after a process restart.
        Coordinator Open() => new(store, Fixture.Scope, simulator, timeProvider: clock);
        State At(int seconds, string status, string? level = null)
        {
            clock.Now = origin.AddSeconds(seconds);
            var state = Open().Execute(policy, request, seconds == 0 ? "run" : "resume");
            Check(state.Status == status, $"at {seconds} expected {status}, got {state.Status} {state.Error}");
            Check((state.NextCiPollAt != null) == (status == "CI_PENDING"), "next poll eligibility");
            if (level != null)
                Check(state.CiWaits?.Values.Any(w => w.Level == level) == true, "missing level " + level);
            Check(state.Retries == 0 && state.Releases.Count == 0 && simulator.Selected().Generation == 41,
                "CI wait must preserve the approved generation");
            return state;
        }

        switch (id)
        {
            case "K01":
                At(0, "CI_PENDING", "waiting");
                try { Open().Execute(policy, request, "retry"); throw new Exception("Retried a running job."); }
                catch (InvalidDataException e) when (e.Message.Contains("Retry limit")) { }
                Check(At(1799, "CI_PENDING", "waiting").NextCiPollAt == origin.AddMinutes(30), "progress boundary");
                At(1800, "CI_PENDING", "progress");
                At(3600, "CI_PENDING", "warning");
                At(21599, "CI_PENDING", "warning");
                At(21600, "CI_ATTENTION", "attention");
                break;
            case "K02":
                response = "queued";
                At(0, "CI_PENDING");
                At(17999, "CI_PENDING");
                response = "running";
                At(19800, "CI_PENDING", "progress");
                At(21600, "CI_PENDING", "warning");
                At(39600, "CI_ATTENTION");
                break;
            case "K03":
                response = "missing";
                At(0, "CI_PENDING");
                At(899, "CI_PENDING");
                At(900, "CI_ATTENTION");
                break;
            case "K04":
                At(0, "CI_PENDING");
                response = "offline";
                At(1200, "CI_PENDING");
                At(2100, "CI_ATTENTION");
                response = "running";
                At(3600, "CI_PENDING", "warning");
                break;
            case "K05":
                At(0, "CI_PENDING");
                response = "timed_out";
                var timeout = At(21600, "CI_FAILED");
                Check(timeout.Error!.Contains("timed_out") && timeout.Integrated.Count == policy.Members.Length,
                    "confirmed timeout on the integrated commits");
                response = "success";
                Check(Open().Execute(policy, request, "retry").Status == "COMPLETED", "confirmed retry");
                return;
            case "K06":
                At(0, "CI_PENDING");
                At(10, "CI_PENDING", "progress");
                At(20, "CI_PENDING", "warning");
                At(60, "CI_ATTENTION");
                response = "mixed";
                Check(At(61, "CI_FAILED").Error!.Contains("docs is failed"), "red hidden by slow sibling");
                response = "retry-docs";
                var retry = Open().Execute(policy, request, "retry");
                Check(retry.Status == "CI_ATTENTION" && retry.CiWaits!["pre/inspector/0"].Since == origin &&
                    retry.Checks["pre/inspector/1"].Single(r => r.Name == "docs").Attempt == 2,
                    "retry must preserve the active sibling's original run and elapsed time");
                return;
        }

        response = "success";
        var result = id == "K04"
            ? ResumeDuePoll()
            : Open().Execute(policy, request, "resume");
        Check(result.Status == "COMPLETED" && result.CiWaits == null && result.NextCiPollAt == null,
            "no stale waits after verified success");

        State ResumeDuePoll()
        {
            using var cancel = new CancellationTokenSource();
            cancel.Cancel();
            try
            {
                Open().WaitForCiAsync(policy, request, cancel.Token).GetAwaiter().GetResult();
                throw new Exception("Ignored cancelled monitor.");
            }
            catch (OperationCanceledException) { }
            clock.Now = origin.AddHours(2);
            return Open().WaitForCiAsync(policy, request, CancellationToken.None).GetAwaiter().GetResult();
        }
    }
}
