using System.IO;
using System.Text.Json.Nodes;

namespace Vaw.Setup;

// The cleanup engine owns eligibility, project coverage and budget decisions.
// Only group measured items here. A report can cover several installations.
internal sealed class ArtifactReport
{
    internal sealed record Artifact(JsonObject Source)
    {
        public string Path => Source.Str("path");
        public string Name => System.IO.Path.GetFileName(Path);
        public string Status => Source.Str("retentionStatus").Replace('_', ' ');
        public string Reasons => string.Join(", ", Source.Strings("reasons"));
        public long Logical => Bytes(Source, "logicalBytes");
        public long Reclaimable => Bytes(Source, "reclaimableBytes");
        public string Size => FormatBytes(Logical);
        public string Summary => string.Join("   ·   ", new[] { Status, Source.Str("category"), Reasons.Replace('_', ' ') }
            .Where(s => s.Length > 0));

        public IEnumerable<KeyValuePair<string, string>> Details()
        {
            yield return new("Retention", Status);
            yield return new("Verdict", Source.Str("verdict"));
            if (Reasons.Length > 0) yield return new("Reasons", Reasons);
            foreach (var (key, label) in new[] { ("eligibleAt", "Eligible from"), ("reviewAt", "Review") })
                if (Source.Str(key) is { Length: > 0 } stamp) yield return new(label, LocalTime(stamp));

            var finishReasons = Source.Strings("finishReasons");
            if (Source["finishEligible"] is JsonValue check && check.TryGetValue<bool>(out var eligible))
                yield return new("Finish preview", eligible ? "Checks passed · preview only" : "Blocked");
            else if (finishReasons.Length > 0) yield return new("Finish preview", "Incomplete");
            if (finishReasons.Length > 0) yield return new("Finish reasons", string.Join(", ", finishReasons));

            var uses = Source.Items("uses").ToArray();
            yield return new("Declared uses", uses.Length.ToString());
            foreach (var use in uses)
                yield return new("Consumer", string.Join("   ·   ", new[] { use.Str("by"), use.Str("task"),
                    LocalTime(use.Str("since")), use.Str("file") }.Where(s => s.Length > 0)));
            yield return new("Logical size", $"{Size}  ({Logical:N0} B)");
            yield return new("Reclaimable", $"{FormatBytes(Reclaimable)}  ({Reclaimable:N0} B)");
            yield return new("Folder", Path);
            yield return new("Project", Source.Str("project"));
            if (Source.Str("lastActivity") is { Length: > 0 } last) yield return new("Last activity", LocalTime(last));
            foreach (var (key, label) in new[] { ("category", "Category"), ("state", "Record"),
                         ("outcome", "Outcome"), ("responsible", "Agent"), ("task", "Task"),
                         ("campaign", "Campaign"), ("purpose", "Purpose"), ("artifactId", "Artifact ID"),
                         ("fixtureKey", "Fixture"), ("identity", "Identity") })
                if (Source.Str(key) is { Length: > 0 } value) yield return new(label, value);
            if (Source.Strings("dependencies") is { Length: > 0 } links)
                yield return new("Dependencies", string.Join(Environment.NewLine, links));
        }
    }

    internal sealed record Group(string Key, Artifact[] Items, JsonObject? Budget = null)
    {
        public string Title => Key.Length == 0 ? "Unassigned" :
            Budget is null ? Key : Path.GetFileName(Path.TrimEndingDirectorySeparator(Key));
        public long Logical => Items.Sum(i => i.Logical);
        public string Size => FormatBytes(Logical);
        public string Summary => $"{Items.Length:N0} {(Items.Length == 1 ? "item" : "items")}   ·   " +
                                 $"{FormatBytes(Items.Sum(i => i.Reclaimable))} reclaimable";
        public bool Alert => Budget.Flag("blockNew") || Budget.Flag("partial") ||
            Budget.Str("level") is "warning" or "critical" or "exceeded" or "unknown";
        public string BudgetText
        {
            get
            {
                if (Budget == null) return "";
                string usage = Budget["logicalBytes"] == null ? "Unknown usage" : FormatBytes(Bytes(Budget, "logicalBytes"));
                long limit = Bytes(Budget, "limitBytes");
                string amount = limit > 0 ? $"{usage} / {FormatBytes(limit)}" : usage;
                return $"Work roots   {amount}   ·   {Budget.Str("level")}" +
                    (Budget.Flag("partial") ? "   ·   Partial scan" : "") +
                    (Budget.Flag("blockNew") ? Environment.NewLine + "New output blocked" : "");
            }
        }
    }

    public JsonObject Source { get; }
    public Group[][] Views { get; }
    public string Totals { get; }
    public int Alerts => Views[0].Count(g => g.Alert);

    public static ArtifactReport? Read(JsonObject result)
    {
        if (result.Str("contractId") != "void.workspace-cleanup/2" || result["items"] is not JsonArray items ||
            result["budgets"] is not JsonArray budgets || items.Any(i => i.Str("path") == "" || i.Str("project") == "") ||
            budgets.Any(b => b.Str("project") == "")) return null;
        return new ArtifactReport(result);
    }

    private ArtifactReport(JsonObject result)
    {
        Source = result;
        var items = result.Items("items").Select(i => new Artifact(i.AsObject())).OrderByDescending(a => a.Logical).ToArray();
        Totals = $"{items.Length:N0} {(items.Length == 1 ? "item" : "items")}   ·   {FormatBytes(items.Sum(i => i.Logical))} logical" +
                 $"   ·   {FormatBytes(items.Sum(i => i.Reclaimable))} reclaimable";
        var projects = items.ToLookup(i => i.Source.Str("project"), StringComparer.OrdinalIgnoreCase);
        var budgets = result.Items("budgets").ToDictionary(b => b.Str("project"), b => b.AsObject(), StringComparer.OrdinalIgnoreCase);
        var roots = projects.Select(g => g.Key).Union(budgets.Keys, StringComparer.OrdinalIgnoreCase);
        Group[] Aggregate(string key) => items.GroupBy(i => i.Source.Str(key))
            .Select(g => new Group(g.Key, g.ToArray())).OrderByDescending(g => g.Logical).ToArray();
        Views = [
            roots.Select(key => new Group(key, projects[key].ToArray(), budgets.GetValueOrDefault(key)))
                .OrderByDescending(g => g.Alert).ThenByDescending(g => g.Logical).ToArray(),
            Aggregate("task"), Aggregate("campaign"), Aggregate("responsible")
        ];
    }

    public static string LocalTime(string stamp) =>
        DateTimeOffset.TryParse(stamp, out var date) ? date.ToLocalTime().ToString("g") : stamp;

    private static long Bytes(JsonObject node, string field) =>
        node[field] is JsonValue value && value.TryGetValue<long>(out long bytes) ? bytes : 0;

    private static string FormatBytes(long bytes)
    {
        string[] units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"];
        double amount = bytes;
        int unit = 0;
        while (amount >= 1024 && unit < units.Length - 1) { unit++; amount /= 1024; }
        return $"{amount:0.##} {units[unit]}";
    }
}
