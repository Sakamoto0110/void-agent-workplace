using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public static class Domain
{
    public static void Initialize(SqliteConnection db, SqliteTransaction tx)
    {
        using var command = db.CreateCommand();
        command.Transaction = tx;
        command.CommandText = """
            CREATE INDEX IF NOT EXISTS events_scope_time ON events(installation, sent_at);
            CREATE INDEX IF NOT EXISTS events_operation ON events(operation, installation, sent_at);
            CREATE TABLE IF NOT EXISTS logs(
                event_id TEXT PRIMARY KEY REFERENCES events(id), severity TEXT NOT NULL,
                code TEXT NOT NULL, duration_ms INTEGER NOT NULL CHECK(duration_ms >= 0)) STRICT;
            CREATE INDEX IF NOT EXISTS log_severity ON logs(severity, event_id);

            CREATE TABLE IF NOT EXISTS projects(
                event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                workspace TEXT, project TEXT NOT NULL, root TEXT NOT NULL,
                revision TEXT NOT NULL, hash TEXT NOT NULL) STRICT;
            CREATE INDEX IF NOT EXISTS project_scope ON projects(installation, workspace, project, revision);

            CREATE TABLE IF NOT EXISTS bridge_events(
                event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                workspace TEXT, project TEXT, pair TEXT NOT NULL, platform TEXT NOT NULL,
                chat_ref TEXT NOT NULL, action TEXT NOT NULL, CHECK(workspace IS NOT NULL OR project IS NOT NULL)) STRICT;
            CREATE INDEX IF NOT EXISTS bridge_pair ON bridge_events(installation, pair, platform, chat_ref);
            CREATE VIEW IF NOT EXISTS bridge_summary AS
                SELECT b.installation, workspace, project, pair, platform, chat_ref,
                       sum(action='connected') connections, sum(action='disconnected') disconnections,
                       sum(action='sent') sent, sum(action='received') received, max(sent_at) last_seen
                FROM bridge_events b JOIN events e ON e.id=b.event_id
                GROUP BY b.installation, workspace, project, pair, platform, chat_ref;

            CREATE TABLE IF NOT EXISTS definitions(
                event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                type TEXT NOT NULL, scope TEXT NOT NULL, name TEXT NOT NULL, version TEXT NOT NULL,
                generation INTEGER NOT NULL, author TEXT NOT NULL, artifact TEXT NOT NULL, hash TEXT NOT NULL) STRICT;
            CREATE INDEX IF NOT EXISTS definition_version ON definitions(installation, scope, type, name, version, generation);

            CREATE TABLE IF NOT EXISTS validation_plans(
                event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                target TEXT NOT NULL, procedure TEXT NOT NULL, expected_result TEXT NOT NULL,
                expected_failure TEXT NOT NULL, fault_schedule TEXT NOT NULL) STRICT;
            CREATE TABLE IF NOT EXISTS validation_attempts(
                event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                plan TEXT NOT NULL, seed INTEGER NOT NULL, source TEXT NOT NULL, revision TEXT NOT NULL,
                working_state TEXT NOT NULL, environment TEXT NOT NULL, build TEXT NOT NULL,
                exclusions TEXT NOT NULL, evidence TEXT NOT NULL, observed_fault TEXT NOT NULL,
                recovery TEXT NOT NULL, cleanup TEXT NOT NULL, outcome TEXT NOT NULL) STRICT;
            CREATE INDEX IF NOT EXISTS attempt_plan ON validation_attempts(installation, plan, seed, revision);
            -- Attempts may arrive before their plan. Never resolve another installation's reference.
            CREATE VIEW IF NOT EXISTS validation_history AS
                SELECT a.*, p.target, p.procedure, p.expected_result, p.expected_failure, p.fault_schedule
                FROM validation_attempts a LEFT JOIN validation_plans p
                ON p.installation=a.installation AND p.event_id=a.plan;

            -- Observations are historical. The latest view cannot authorize an operation.
            CREATE TABLE IF NOT EXISTS catalog_observations(
                event_id TEXT PRIMARY KEY REFERENCES events(id), installation TEXT NOT NULL,
                type TEXT NOT NULL, name TEXT NOT NULL, version TEXT NOT NULL, source TEXT NOT NULL,
                revision TEXT NOT NULL, hash TEXT, status TEXT NOT NULL,
                CHECK((status='missing' AND hash IS NULL) OR (status='present' AND hash IS NOT NULL))) STRICT;
            CREATE INDEX IF NOT EXISTS catalog_entry ON catalog_observations(installation, type, name, version, source);
            CREATE VIEW IF NOT EXISTS catalog_current AS
                WITH observations AS (
                    SELECT c.*, e.sent_at observed_at, row_number() OVER recent position,
                           lead(hash) OVER recent previous_hash, lead(revision) OVER recent previous_revision
                    FROM catalog_observations c JOIN events e ON e.id=c.event_id
                    WINDOW recent AS (PARTITION BY c.installation, type, name, version, source
                                      ORDER BY e.sent_at DESC, c.event_id DESC)
                )
                SELECT event_id, installation, type, name, version, source, revision, hash, observed_at,
                       CASE WHEN status='missing' THEN 'missing'
                            WHEN previous_hash<>hash OR previous_revision<>revision THEN 'changed'
                            ELSE 'present' END source_state
                FROM observations WHERE position=1;
            """;
        command.ExecuteNonQuery();
    }

    public static void Validate(Envelope item) => Route(item, null);

    internal static void Project(IWriteSession writer, Envelope item)
    {
        var parameters = new Dictionary<string, object?> { ["$event"] = item.Id };
        if (item.Kind != "log") parameters.Add("$installation", item.InstallationId);
        var sql = Route(item, parameters);
        writer.Insert(sql, parameters);
    }

    // Admission and replay use the same closed field list. No raw JSON is stored.
    private static string Route(Envelope item, Dictionary<string, object?>? insert)
    {
        var body = new Fields(item.Body, insert);
        string sql;
        switch (item.Kind)
        {
            case "log":
                body.Choice("severity", "trace", "debug", "info", "warn", "error", "fatal");
                body.Code("code");
                body.Number("durationMs");
                if (item.Version == 2)
                {
                    body.Id("component");
                    sql = """
                        INSERT INTO logs(event_id,severity,code,duration_ms,component)
                        VALUES($event,$severity,$code,$durationMs,$component)
                        """;
                }
                else sql = "INSERT INTO logs(event_id,severity,code,duration_ms) VALUES($event,$severity,$code,$durationMs)";
                break;
            case "operation":
                body.Id("source");
                body.Digest("revision", revision: true);
                sql = """
                    INSERT INTO operation_sources(event_id,installation,source,revision)
                    VALUES($event,$installation,$source,$revision)
                    """;
                break;
            case "observation":
                body.Id("attempt");
                body.Choice("phase", "fault", "recovery", "cleanup", "result");
                body.Id("result");
                body.Path("evidence");
                sql = """
                    INSERT INTO validation_observations(event_id,installation,attempt,phase,result,evidence)
                    VALUES($event,$installation,$attempt,$phase,$result,$evidence)
                    """;
                break;
            case "decision":
                body.Id("attempt");
                body.Digest("revision", revision: true);
                body.Choice("verdict", "accept", "reject", "defer");
                body.Path("evidence");
                sql = """
                    INSERT INTO release_decisions(event_id,installation,attempt,revision,verdict,evidence)
                    VALUES($event,$installation,$attempt,$revision,$verdict,$evidence)
                    """;
                break;
            case "project":
                body.Id("workspace", nullable: true);
                body.Id("project");
                body.Path("root", absolute: true);
                body.Digest("revision", revision: true);
                body.Digest("hash");
                sql = """
                    INSERT INTO projects(event_id,installation,workspace,project,root,revision,hash)
                    VALUES($event,$installation,$workspace,$project,$root,$revision,$hash)
                    """;
                break;
            case "bridge":
                var workspace = body.Id("workspace", nullable: true);
                var project = body.Id("project", nullable: true);
                if (workspace is null && project is null) throw Invalid();
                body.Id("pair");
                body.Choice("platform", "codex", "claude-code", "claude-desktop");
                body.Digest("chatRef");
                body.Choice("action", "connected", "disconnected", "sent", "received");
                sql = """
                    INSERT INTO bridge_events(event_id,installation,workspace,project,pair,platform,chat_ref,action)
                    VALUES($event,$installation,$workspace,$project,$pair,$platform,$chatRef,$action)
                    """;
                break;
            case "definition":
                body.Choice("type", "template", "schema");
                body.Id("scope");
                body.Id("name");
                body.Id("version");
                body.Number("generation", minimum: 1);
                body.Id("author");
                body.Path("artifact");
                body.Digest("hash");
                sql = """
                    INSERT INTO definitions(event_id,installation,type,scope,name,version,generation,author,artifact,hash)
                    VALUES($event,$installation,$type,$scope,$name,$version,$generation,$author,$artifact,$hash)
                    """;
                break;
            case "plan":
                body.Id("target");
                body.Id("procedure");
                body.Id("expectedResult");
                body.Id("expectedFailure");
                body.Id("faultSchedule");
                sql = """
                    INSERT INTO validation_plans(event_id,installation,target,procedure,expected_result,expected_failure,fault_schedule)
                    VALUES($event,$installation,$target,$procedure,$expectedResult,$expectedFailure,$faultSchedule)
                    """;
                break;
            case "attempt":
                body.Id("plan");
                body.Number("seed");
                body.Id("source");
                body.Digest("revision", revision: true);
                body.Choice("workingState", "clean", "dirty", "unknown");
                body.Id("environment");
                body.Id("build");
                body.Id("exclusions");
                body.Path("evidence");
                body.Id("observedFault");
                body.Choice("recovery", "pass", "fail", "skipped");
                body.Choice("cleanup", "pass", "fail", "skipped");
                body.Choice("outcome", "pass", "fail", "partial", "blocked");
                sql = """
                    INSERT INTO validation_attempts(event_id,installation,plan,seed,source,revision,working_state,
                        environment,build,exclusions,evidence,observed_fault,recovery,cleanup,outcome)
                    VALUES($event,$installation,$plan,$seed,$source,$revision,
                        $workingState,$environment,$build,$exclusions,$evidence,$observedFault,$recovery,$cleanup,$outcome)
                    """;
                break;
            case "catalog":
                body.Choice("type", "installation", "skill", "capability", "package");
                body.Id("name");
                body.Id("version");
                body.Path("source");
                body.Digest("revision", revision: true);
                var status = body.Choice("status", "present", "missing");
                body.Digest("hash", missing: status == "missing");
                sql = """
                    INSERT INTO catalog_observations(event_id,installation,type,name,version,source,revision,hash,status)
                    VALUES($event,$installation,$type,$name,$version,$source,$revision,$hash,$status)
                    """;
                break;
            default: throw Invalid();
        }
        body.Finish();
        return sql;
    }

    private static InvalidDataException Invalid() => new("Invalid structured event body.");

    private sealed class Fields
    {
        private readonly Dictionary<string, JsonElement> fields = new(StringComparer.Ordinal);
        private readonly Dictionary<string, object?>? parameters;

        public Fields(JsonElement body, Dictionary<string, object?>? parameters)
        {
            this.parameters = parameters;
            if (body.ValueKind != JsonValueKind.Object) throw Invalid();
            foreach (var property in body.EnumerateObject())
                if (!fields.TryAdd(property.Name, property.Value)) throw Invalid();
        }

        public void Finish()
        {
            if (fields.Count != 0) throw Invalid();
        }

        private JsonElement Take(string key) => fields.Remove(key, out var value) ? value : throw Invalid();

        private string? Text(string key, bool nullable = false)
        {
            var field = Take(key);
            if (field.ValueKind != JsonValueKind.String && !(nullable && field.ValueKind == JsonValueKind.Null))
                throw Invalid();
            var value = field.GetString();
            if (value is { Length: 0 or > 512 }) throw Invalid();
            parameters?.Add("$" + key, value);
            return value;
        }

        public string? Id(string key, bool nullable = false)
        {
            var value = Text(key, nullable);
            if (value != null && !Regex.IsMatch(value, @"\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z")) throw Invalid();
            return value;
        }

        public string Choice(string key, params string[] allowed)
        {
            var value = Text(key)!;
            return allowed.Contains(value, StringComparer.Ordinal) ? value : throw Invalid();
        }

        public void Code(string key)
        {
            var value = Text(key)!;
            if (value.Length > 128 || !Regex.IsMatch(value, @"\A[a-z][a-z0-9_-]*(?:\.[a-z][a-z0-9_-]*)+\z"))
                throw Invalid();
        }

        public void Number(string key, long minimum = 0)
        {
            var value = Take(key);
            if (value.ValueKind != JsonValueKind.Number || !value.TryGetInt64(out var number) || number < minimum)
                throw Invalid();
            parameters?.Add("$" + key, number);
        }

        public void Digest(string key, bool revision = false, bool missing = false)
        {
            var value = Text(key, missing);
            if (value is null) return; // Only an explicitly missing catalog source permits null.
            if (missing || (value.Length != 64 && !(revision && value.Length == 40)) ||
                !value.All(char.IsAsciiHexDigitLower)) throw Invalid();
        }

        // Paths are references only. No event causes filesystem access.
        public void Path(string key, bool absolute = false)
        {
            var path = Text(key)!.Replace('\\', '/');
            if (absolute)
            {
                if (path.StartsWith('/')) path = path[1..];
                else if (Regex.IsMatch(path, @"\A[A-Za-z]:/")) path = path[3..];
                else throw Invalid();
            }
            if (path.Split('/').Any(part => part is "." or ".." || !Regex.IsMatch(part, @"\A[A-Za-z0-9_.-]+\z")))
                throw Invalid();
        }
    }
}
