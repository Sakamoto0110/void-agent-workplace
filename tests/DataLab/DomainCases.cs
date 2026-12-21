using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public static class DomainCases
{
    public static void Run(Action<Envelope> submit, SqliteConnection reader)
    {
        long time = 1_700_000_000_000;
        var revision = new string('a', 40);
        var hash = new string('b', 64);
        var chatRef = new string('c', 64);
        void Send(string id, string kind, object body) =>
            submit(new(id, "team", "op-domain", kind, ++time, JsonSerializer.SerializeToElement(body)));
        void Check(string query)
        {
            if (reader.Value(query) != "1") throw new InvalidOperationException("Projection check failed: " + query);
        }

        foreach (var project in new[] { "engine", "editor" })
            Send(project, "project", new { workspace = "suite", project, root = $"C:/fixtures/suite/{project}", revision, hash });
        Send("log-work", "log", new { severity = "info", code = "work.completed", durationMs = 123 });
        Check("""
            SELECT count(*)=1 FROM events e JOIN logs l ON l.event_id=e.id
            WHERE e.installation='team' AND e.operation='op-domain' AND l.severity='info' AND l.duration_ms=123
              AND (SELECT count(*) FROM projects WHERE installation=e.installation AND workspace='suite')=2
            """);

        // Workspace activity must not attribute a conversation to the first member checkout.
        foreach (var action in new[] { "connected", "sent", "received", "disconnected" })
            Send("bridge-" + action, "bridge", new {
                workspace = "suite", project = (string?)null, pair = "pair-1", platform = "codex", chatRef, action });
        Check("""
            SELECT count(*)=1 FROM bridge_summary WHERE installation='team' AND workspace='suite'
                AND project IS NULL AND connections=1 AND disconnections=1 AND sent=1 AND received=1
            """);

        foreach (var type in new[] { "template", "schema" })
            Send(type, "definition", new { type, scope = "suite", name = "receipt", version = "1", generation = 2,
                author = "agent-1", artifact = $"definitions/receipt.{type}.json", hash });
        Check("SELECT count(*)=2 FROM definitions WHERE name='receipt' AND version='1' AND generation=2 AND scope='suite'");

        void Attempt(string outcome, string observedFault) =>
            Send("attempt-" + outcome, "attempt", new {
                plan = "plan-1", seed = 42, source = "engine", revision, workingState = "clean",
                environment = "win-x64", build = "candidate-2", exclusions = "none", evidence = $"checks/{outcome}.json",
                observedFault, recovery = outcome, cleanup = "pass", outcome });
        Attempt("fail", "none");
        Check("SELECT count(*)=1 FROM validation_history WHERE plan='plan-1' AND target IS NULL");
        Send("plan-1", "plan", new { target = "writer", procedure = "retry", expectedResult = "recovered",
            expectedFailure = "busy", faultSchedule = "lock-before-commit" });
        Attempt("pass", "busy");
        Send("observed", "observation", new { attempt = "attempt-fail", phase = "fault",
            result = "none", evidence = "checks/fail.json" });
        Send("rejected", "decision", new { attempt = "attempt-fail", revision,
            verdict = "reject", evidence = "reviews/first.json" });
        Send("deferred", "decision", new { attempt = "attempt-pass", revision,
            verdict = "defer", evidence = "reviews/second.json" });
        Send("different-source", "decision", new { attempt = "attempt-pass", revision = new string('c', 40),
            verdict = "accept", evidence = "reviews/other.json" });
        submit(new("different-installation", "other", "op-domain", "observation", ++time,
            JsonSerializer.SerializeToElement(new { attempt = "attempt-pass", phase = "cleanup",
                result = "pass", evidence = "checks/other.json" })));
        Check("""
            SELECT count(*)=5 AND count(plan)=3 AND sum(phase='decision' AND outcome='pass' AND result='defer')=1
              AND sum(plan IS NULL AND event_id IN ('different-source','different-installation'))=2
            FROM validation_timeline
            """);

        void Catalog(string id, string type, string? digest) =>
            Send(id, "catalog", new { type, name = "sample", version = "1", source = $"fixtures/{type}.json",
                revision, hash = digest, status = digest == null ? "missing" : "present" });
        foreach (var type in new[] { "installation", "skill", "capability", "package" }) Catalog(type, type, hash);
        Catalog("changed", "skill", new string('d', 64));
        Catalog("missing", "package", null);
        Check("""
            SELECT count(*)=4 AND sum(type='skill' AND source_state='changed')=1
                AND sum(type='package' AND source_state='missing')=1 FROM catalog_current WHERE installation='team'
            """);
        Check("""
            SELECT count(*)=2 AND count(DISTINCT observed_fault)=2 AND count(DISTINCT outcome)=2
                AND count(DISTINCT revision)=1 FROM validation_history
                WHERE plan='plan-1' AND seed=42 AND fault_schedule='lock-before-commit'
            """);

        void Reject(string kind, object body)
        {
            try { Domain.Validate(new("invalid", "team", "op-domain", kind, time, JsonSerializer.SerializeToElement(body))); }
            catch (InvalidDataException) { return; }
            throw new InvalidOperationException("Unexpectedly accepted invalid " + kind + " event.");
        }
        Reject("log", new { severity = "info", code = "work.completed", durationMs = 1, message = "text" });
        Reject("log", new { severity = "info", code = "work.completed" });
        Reject("log", new { severity = "info", code = "free text", durationMs = 1 });
        Reject("log", new { severity = "info", code = "work.completed", durationMs = -1 });
        Reject("log", new { severity = "info", code = "work.completed", durationMs = "1" });
        Reject("catalog", new { type = "skill", name = "sample", version = "1", source = "fixtures/skill.json",
            revision, hash, status = "missing" });
        Reject("project", new { workspace = "suite", project = "engine", root = "C:/fixtures/../other", revision, hash });
        Reject("bridge", new { workspace = "suite", project = "engine", pair = "pair-1", platform = "codex",
            chatRef = "raw-chat-id", action = "connected" });
        Reject("bridge", new { workspace = "suite", project = "engine", pair = "pair-1", platform = "codex",
            chatRef, action = "sent", body = "text" });
    }
}
