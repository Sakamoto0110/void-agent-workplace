using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public static class Telemetry
{
    // Only the fields used below can cross from a dashboard into the queue.
    // In particular, the run display name, legend and operation labels stay local.
    private sealed record Snapshot(int Version, string Run, DateTimeOffset Observed, string? Tokenizer,
        Metric Original, Metric Prepared, Metric Output, Turn[] Turns, Metric[] Steps);
    private sealed record Metric(string Source, long? Tokens, string? Method, string? Id, long? Time,
        string? Turn, string? Request, string? Parent, long? Ms, string? Outcome);
    private sealed record Turn(string Id, string Client, string? Model, string Revision, long Observed,
        Usage? Usage, Usage[] Requests);
    private sealed record Usage(long? InputTokens, long? CachedInputTokens, long? OutputTokens,
        string? Status, long? Observations, string? Reason, string? Id, string? RetryOf, int? Attempt);

    [JsonUnmappedMemberHandling(JsonUnmappedMemberHandling.Disallow)]
    private sealed record Measurement(string Level, string Sample, string Turn, string Source,
        string? Method = null, string? Tokenizer = null, long? Tokens = null, long? InputTokens = null,
        long? CachedInputTokens = null, long? OutputTokens = null, long? Observations = null,
        string? Status = null, string? Client = null, string? Model = null, string? Revision = null,
        string? RetryOf = null, int? Attempt = null, string? Request = null, string? Parent = null,
        long? ElapsedMs = null);

    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        AllowDuplicateProperties = false
    };

    public static void Initialize(SqliteConnection db, SqliteTransaction tx)
    {
        db.Exec("""
            CREATE TABLE IF NOT EXISTS telemetry(
                installation TEXT NOT NULL, operation TEXT NOT NULL, event_id TEXT NOT NULL,
                observed INTEGER NOT NULL, level TEXT NOT NULL, sample TEXT NOT NULL,
                turn TEXT NOT NULL, source TEXT NOT NULL, method TEXT, tokenizer TEXT,
                tokens INTEGER, input_tokens INTEGER, cached_input_tokens INTEGER, output_tokens INTEGER,
                observations INTEGER, status TEXT, client TEXT, model TEXT, revision TEXT,
                retry_of TEXT, attempt INTEGER, request TEXT, parent TEXT, elapsed_ms INTEGER,
                PRIMARY KEY(installation, operation, level, turn, sample)
            ) STRICT;
            CREATE INDEX IF NOT EXISTS telemetry_time ON telemetry(installation, observed);
            """, tx);
    }

    internal static void Project(IWriteSession writer, SqliteTransaction tx, Envelope item)
    {
        var body = item.Body.GetRawText();
        if (item.Body.GetProperty("level").GetString() is "turn" or "request")
        {
            using var command = writer.Db.CreateCommand();
            command.Transaction = tx;
            command.Parameters.AddWithValue("$installation", item.InstallationId);
            command.Parameters.AddWithValue("$operation", item.OperationId);
            command.Parameters.AddWithValue("$body", body);
            // A later observation clock cannot change an existing call or reassign a turn.
            command.CommandText = """
                SELECT CASE level
                    WHEN 'turn' THEN client IS ($body ->> 'client') AND model IS ($body ->> 'model')
                        AND revision IS ($body ->> 'revision')
                    WHEN 'request' THEN input_tokens IS ($body ->> 'inputTokens')
                        AND cached_input_tokens IS ($body ->> 'cachedInputTokens')
                        AND output_tokens IS ($body ->> 'outputTokens')
                        AND retry_of IS ($body ->> 'retryOf') AND attempt IS ($body ->> 'attempt')
                END FROM telemetry WHERE installation=$installation AND operation=$operation
                    AND level=($body ->> 'level') AND turn=($body ->> 'turn') AND sample=($body ->> 'sample')
                """;
            Require(command.ExecuteScalar() is null or 1L);
        }
        // Turn totals are cumulative. Only the latest snapshot contributes to the
        // projection. A request has no independent clock in T13, so keep its first sighting.
        writer.Insert("""
            INSERT INTO telemetry(installation,operation,event_id,observed,level,sample,turn,source,method,
                tokenizer,tokens,input_tokens,cached_input_tokens,output_tokens,observations,status,client,
                model,revision,retry_of,attempt,request,parent,elapsed_ms)
            VALUES ($installation, $operation, $event, $observed,
                $body ->> 'level', $body ->> 'sample', $body ->> 'turn', $body ->> 'source',
                $body ->> 'method', $body ->> 'tokenizer', $body ->> 'tokens',
                $body ->> 'inputTokens', $body ->> 'cachedInputTokens', $body ->> 'outputTokens',
                $body ->> 'observations', $body ->> 'status', $body ->> 'client',
                $body ->> 'model', $body ->> 'revision', $body ->> 'retryOf',
                $body ->> 'attempt', $body ->> 'request', $body ->> 'parent', $body ->> 'elapsedMs')
            ON CONFLICT(installation, operation, level, turn, sample) DO UPDATE SET
                event_id=excluded.event_id, observed=excluded.observed, source=excluded.source,
                method=excluded.method, tokenizer=excluded.tokenizer, tokens=excluded.tokens,
                status=excluded.status, observations=excluded.observations,
                input_tokens=excluded.input_tokens, cached_input_tokens=excluded.cached_input_tokens,
                output_tokens=excluded.output_tokens
            WHERE excluded.observed >= telemetry.observed AND
                (excluded.level='run' OR (excluded.level='turn' AND telemetry.status!='Complete'
                 AND coalesce(excluded.input_tokens,-1) >= coalesce(telemetry.input_tokens,-1)
                 AND coalesce(excluded.cached_input_tokens,-1) >= coalesce(telemetry.cached_input_tokens,-1)
                 AND coalesce(excluded.output_tokens,-1) >= coalesce(telemetry.output_tokens,-1)
                 AND coalesce(excluded.observations,-1) >= coalesce(telemetry.observations,-1)));
            """, new()
            {
                ["$installation"] = item.InstallationId, ["$operation"] = item.OperationId,
                ["$body"] = body, ["$event"] = item.Id, ["$observed"] = item.SentAt
            });
    }

    private static void Require(bool condition)
    {
        if (!condition) throw new InvalidDataException("Invalid T13 measurement.");
    }

    private static T Read<T>(ReadOnlySpan<char> data) where T : class
    {
        try { return JsonSerializer.Deserialize<T>(data, Json) ?? throw new InvalidDataException(); }
        catch (JsonException) { throw new InvalidDataException("Invalid T13 JSON."); }
    }

    private static string EventId(string installation, string run, long observed, Measurement row)
    {
        // T13 can update a turn or run within the same millisecond. Include the
        // normalized reading in that revision. Step identities are immutable.
        var identity = JsonSerializer.SerializeToUtf8Bytes(new
        {
            installation, run, row.Level, row.Sample,
            turn = row.Level == "request" ? row.Turn : null,
            time = row.Level == "step" ? 0 : observed,
            revision = row.Level is "run" or "turn" ? row : null
        }, Json);
        return "t13-" + Convert.ToHexString(SHA256.HashData(identity));
    }

    public static void Validate(Envelope item)
    {
        Require(item.Kind == "telemetry" && item.Body.ValueKind == JsonValueKind.Object);
        Require(RunKey(item.OperationId));
        var row = Read<Measurement>(item.Body.GetRawText());
        Check(row);
        Require(item.Id == EventId(item.InstallationId, item.OperationId, item.SentAt, row));
    }

    private static bool Id(string? value) =>
        value != null && Regex.IsMatch(value, @"\A[A-Za-z0-9._-]{1,64}\z");

    private static bool RunKey(string value) =>
        Regex.IsMatch(value, @"\A[A-Za-z0-9][A-Za-z0-9_.-]{0,95}\z") && !value.EndsWith('.') &&
        !Regex.IsMatch(value, @"(?i)^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\.|$)");

    private static void Check(Measurement row)
    {
        foreach (var count in new[] { row.Tokens, row.InputTokens, row.CachedInputTokens,
                     row.OutputTokens, row.Observations, row.ElapsedMs })
            Require(count is null or >= 0 and <= 9007199254740991);
        foreach (var id in new[] { row.Client, row.Model, row.Revision, row.RetryOf, row.Request, row.Parent })
            Require(id == null || Id(id));
        foreach (var label in new[] { row.Method, row.Tokenizer })
            Require(label == null || (label.Length is > 0 and <= 100 && !label.Any(char.IsControl)));
        Require(Id(row.Sample) && (row.Turn == "" || Id(row.Turn)));
        Require(row.CachedInputTokens == null || row.CachedInputTokens <= row.InputTokens);
        if (row.Level != "step") Require(row.Request == null && row.Parent == null && row.ElapsedMs == null);
        if (row.Level != "turn") Require(row.Client == null && row.Model == null && row.Revision == null && row.Observations == null);
        if (row.Level != "request") Require(row.Attempt == null && row.RetryOf == null);
        if (row.Level is "run" or "step")
        {
            Require(row.Source is "Counted" or "Reported" or "Estimated" or "Unavailable");
            Require((row.Source == "Unavailable") == (row.Tokens == null));
            Require(row.Source != "Counted" || !string.IsNullOrWhiteSpace(row.Tokenizer));
            Require(row.InputTokens == null && row.OutputTokens == null);
            if (row.Level == "run") Require(row.Status == null && row.Turn == "" && row.Sample is "original" or "prepared" or "output");
            else Require(row.Status is null or "Succeeded" or "Failed" or "Interrupted" or "Skipped" or "Unavailable");
        }
        else
        {
            Require(row.Turn != "" && row.Source is "Reported" or "Unavailable" && row.Tokens == null && row.Tokenizer == null);
            Require(row.Source != "Unavailable" || (row.InputTokens == null && row.OutputTokens == null));
            if (row.Level == "turn")
            {
                Require(row.Sample == row.Turn && Id(row.Client) && Id(row.Revision));
                Require(row.Status is "Partial" or "Complete" or "Unavailable");
                Require((row.Status == "Unavailable") == (row.Source == "Unavailable"));
            }
            else Require(row.Level == "request" && row.Method == null && row.Status == null &&
                row.Attempt > 0 && (row.Attempt == 1) == (row.RetryOf == null));
        }
    }

    public static IEnumerable<Envelope> Import(string file, string runKey, string installationId)
    {
        const string prefix = "document.currentScript.snapshot = ";
        var text = File.ReadAllText(file);
        Require(text.StartsWith(prefix, StringComparison.Ordinal) && text.EndsWith(';'));
        var report = Read<Snapshot>(text.AsSpan(prefix.Length, text.Length - prefix.Length - 1));
        Require(report.Version == 1 && report.Run is { Length: > 0 and <= 100 } && report.Observed != default);
        Require(RunKey(runKey));
        var clock = report.Observed.ToUnixTimeMilliseconds();
        var tokenizer = string.IsNullOrEmpty(report.Tokenizer) ? null : report.Tokenizer;
        var events = new List<Envelope>();
        void Add(long observed, Measurement row)
        {
            Require(observed > 0 && observed <= clock);
            Check(row);
            var id = EventId(installationId, runKey, observed, row);
            events.Add(new Envelope(id, installationId, runKey, "telemetry", observed,
                JsonSerializer.SerializeToElement(row, Json)));
        }

        foreach (var (name, metric) in new[] { ("original", report.Original), ("prepared", report.Prepared), ("output", report.Output) })
        {
            if (metric == null) throw new InvalidDataException("Missing T13 run measurement.");
            Add(clock, new("run", name, "", metric.Source, metric.Method, tokenizer, metric.Tokens));
        }
        var turns = new HashSet<string>();
        var calls = new Dictionary<(string, string), int>();
        foreach (var turn in report.Turns ?? throw new InvalidDataException())
        {
            if (turn == null || !turns.Add(turn.Id)) throw new InvalidDataException("Invalid T13 turn.");
            var usage = turn.Usage;
            var status = usage?.Status ?? "Unavailable";
            Add(turn.Observed, new("turn", turn.Id, turn.Id, status == "Unavailable" ? "Unavailable" : "Reported",
                Method: usage?.Reason, InputTokens: usage?.InputTokens, CachedInputTokens: usage?.CachedInputTokens,
                OutputTokens: usage?.OutputTokens, Observations: usage?.Observations, Status: status,
                Client: turn.Client, Model: string.IsNullOrEmpty(turn.Model) ? null : turn.Model, Revision: turn.Revision));
            foreach (var request in turn.Requests ?? throw new InvalidDataException())
            {
                if (request?.Id == null) throw new InvalidDataException("Missing T13 request ID.");
                var attempt = 1;
                if (request.RetryOf != null)
                {
                    Require(calls.TryGetValue((turn.Id, request.RetryOf), out var previous));
                    attempt += previous;
                }
                Require(request.Attempt == attempt && calls.TryAdd((turn.Id, request.Id), attempt));
                var source = request.InputTokens == null && request.OutputTokens == null ? "Unavailable" : "Reported";
                Add(turn.Observed, new("request", request.Id, turn.Id, source, InputTokens: request.InputTokens,
                    CachedInputTokens: request.CachedInputTokens, OutputTokens: request.OutputTokens,
                    RetryOf: request.RetryOf, Attempt: attempt));
            }
        }

        var steps = new Dictionary<string, string?>();
        foreach (var step in report.Steps ?? throw new InvalidDataException())
        {
            if (step?.Id == null) throw new InvalidDataException("Missing T13 step ID.");
            Require(step.Turn == null || turns.Contains(step.Turn));
            Require(step.Request == null || (step.Turn != null && calls.ContainsKey((step.Turn, step.Request))));
            Require(step.Parent == null || (steps.TryGetValue(step.Parent, out var parent) && parent == step.Turn));
            Require(steps.TryAdd(step.Id, step.Turn));
            Add(step.Time ?? 0, new("step", step.Id, step.Turn ?? "", step.Source, step.Method,
                step.Source == "Counted" ? tokenizer : null, step.Tokens, Status: step.Outcome,
                Request: step.Request, Parent: step.Parent, ElapsedMs: step.Ms));
        }
        return events;
    }
}
