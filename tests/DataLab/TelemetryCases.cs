using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Vaw.Data;

public static class TelemetryCases
{
    internal static string Snapshot(int second)
    {
        const long start = 1735689600000;
        var observed = start + 1000L * second;
        var complete = second == 2;
        var requests = new List<object> {
            new { id = "r1", inputTokens = 80, cachedInputTokens = 35, outputTokens = 10, attempt = 1, reply = "PRIVATE" }
        };
        var steps = new List<object> {
            new { id = "lookup", name = "PRIVATE", secret = "PRIVATE", time = start, turn = "t1",
                request = "r1", source = "Counted", tokens = 12, ms = 45, outcome = "Interrupted" }
        };
        if (complete)
        {
            requests.Add(new { id = "r2", retryOf = "r1", attempt = 2, inputTokens = 65, cachedInputTokens = 10, outputTokens = 20 });
            steps.Add(new { id = "expand", parent = "lookup", request = "r2", turn = "t1", time = observed,
                ms = 9, source = "Unavailable", tokens = (int?)null, method = "Timing only", outcome = "Succeeded" });
        }
        var usage = complete
            ? new { inputTokens = 145, cachedInputTokens = 45, outputTokens = 30, observations = 2, status = "Complete" }
            : new { inputTokens = 80, cachedInputTokens = 35, outputTokens = 10, observations = 1, status = "Partial" };
        return "document.currentScript.snapshot = " + JsonSerializer.Serialize(new {
            version = 1, run = "PRIVATE display name", legend = "PRIVATE legend",
            observed = DateTimeOffset.FromUnixTimeMilliseconds(observed), tokenizer = "o200k_base · tiktoken 0.12",
            original = new { tokens = 0, source = "Counted", method = "Text only", prompt = "PRIVATE" },
            prepared = new { tokens = 64, source = "Estimated", method = "Character ratio" },
            output = complete
                ? new { tokens = (int?)11, source = "Counted", method = "Answer only" }
                : new { tokens = (int?)null, source = "Unavailable", method = "Answer pending" },
            turns = new object[] {
                new { id = "t1", client = "Codex", model = "fixture", revision = "abc123", observed, usage, requests },
                new { id = "t2", client = "Offline", model = "", revision = "abc123", observed = start,
                    usage = new { status = "Unavailable", reason = "Missing usage baseline.", observations = 0 },
                    requests = Array.Empty<object>() }
            }, steps
        }) + ";";
    }

    public static void Run(Action<Envelope> submit, SqliteConnection reader, string tempDir)
    {
        const string key = "pilot-01";
        var file = Path.Combine(Directory.CreateDirectory(Path.Combine(tempDir, key)).FullName, "metrics.js");

        Envelope[] Read(string contents)
        {
            File.WriteAllText(file, contents);
            var events = Telemetry.Import(file, key, "team").ToArray();
            if (JsonSerializer.Serialize(events).Contains("PRIVATE") || File.ReadAllText(file) != contents)
                throw new Exception("T13 leaked content or changed its source.");
            return events;
        }
        void Expect(string sql, string value)
        {
            if (reader.Value(sql) != value) throw new Exception($"Unexpected T13 projection for {sql}.");
        }
        static void Reject(Action action)
        {
            try { action(); }
            catch (InvalidDataException) { return; }
            throw new Exception("Expected invalid T13 data to be rejected.");
        }

        // Write-Report emits an empty tokenizer and null usage when supplied only with timings.
        var timings = Read("""
            document.currentScript.snapshot = {"version":1,"run":"offline","observed":"2025-01-01T00:00:00Z",
              "tokenizer":"","original":{"source":"Unavailable"},"prepared":{"source":"Unavailable"},
              "output":{"source":"Unavailable"},"turns":[{"id":"t1","client":"Offline","model":"",
              "revision":"abc123","observed":1735689600000,"usage":null,"requests":[]}],"steps":[]};
            """);
        if (timings.Length != 4 || timings.Any(x => x.Body.GetProperty("source").GetString() != "Unavailable"))
            throw new Exception("T13 invented counters.");
        var initial = Snapshot(0);
        var complete = Snapshot(2);
        var first = Read(initial);
        foreach (var item in first.Concat(Read(initial))) submit(item);
        Expect("SELECT count(*) FROM events WHERE kind='telemetry' AND operation='pilot-01'", "7");
        Expect("SELECT count(*) FROM telemetry WHERE operation='pilot-01'", "7");
        Expect("SELECT count(*) FROM telemetry WHERE sample='output' AND tokens IS NULL AND method='Answer pending'", "1");
        Expect("SELECT input_tokens FROM telemetry WHERE level='turn' AND status='Partial'", "80");

        var final = Read(complete);
        foreach (var item in final.Concat(Read(complete)).Concat(Read(Snapshot(1)))) submit(item);
        Expect("SELECT count(*) FROM telemetry WHERE installation='team' AND operation='pilot-01'", "9");
        Expect("SELECT tokens FROM telemetry WHERE level='run' AND sample='original' AND tokenizer LIKE 'o200k_base%'", "0");
        Expect("SELECT tokens FROM telemetry WHERE level='run' AND source='Estimated' AND method='Character ratio'", "64");
        Expect("SELECT tokens FROM telemetry WHERE level='run' AND sample='output'", "11");
        Expect("SELECT count(*) FROM telemetry WHERE level='turn' AND status='Complete' AND client='Codex' AND revision='abc123' AND input_tokens=145 AND cached_input_tokens=45 AND output_tokens=30 AND observations=2", "1");
        Expect("SELECT method FROM telemetry WHERE level='turn' AND source='Unavailable' AND input_tokens IS NULL", "Missing usage baseline.");
        Expect("SELECT sum(input_tokens) FROM telemetry WHERE level='request' AND turn='t1'", "145");
        Expect("SELECT retry_of FROM telemetry WHERE sample='r2' AND attempt=2", "r1");
        Expect("SELECT elapsed_ms FROM telemetry WHERE sample='lookup' AND status='Interrupted' AND tokens=12", "45");
        Expect("SELECT elapsed_ms FROM telemetry WHERE sample='expand' AND parent='lookup' AND request='r2' AND method='Timing only' AND tokens IS NULL", "9");

        Reject(() => Read(initial + "throw 42;"));
        Reject(() => Read(initial.Replace(@"""version"":1", @"""version"":1,""version"":1")));
        Reject(() => Read(initial.Replace(@"""cachedInputTokens"":35", @"""cachedInputTokens"":81")));
        Reject(() => Read(initial.Replace(@"""tokens"":12", @"""tokens"":-1")));
        Reject(() => Read(complete.Replace(@"""retryOf"":""r1""", @"""retryOf"":""missing""")));
        Reject(() => Read(complete.Replace(@"""parent"":""lookup""", @"""parent"":""expand""")));
        var changed = Read(Snapshot(3).Replace(@"""inputTokens"":80", @"""inputTokens"":90"));
        Reject(() => submit(changed.Single(x => x.Body.GetProperty("level").GetString() == "request")));
        Expect("SELECT sum(input_tokens) FROM telemetry WHERE level='request' AND turn='t1'", "145");
        var extra = JsonSerializer.Deserialize<Dictionary<string, object>>(first[0].Body)!;
        extra["message"] = "PRIVATE";
        Reject(() => Telemetry.Validate(first[0] with { Body = JsonSerializer.SerializeToElement(extra) }));
    }
}
