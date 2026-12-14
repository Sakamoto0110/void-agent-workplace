using System.Diagnostics;
using System.IO;
using System.Text.Json;

namespace Vaw.Setup;

internal sealed record ActivityEvent(string Id, DateTimeOffset Time, string Source, string Runtime,
    string Operation, string Target, string State, int ProcessId)
{
    public string Stamp => Time.ToLocalTime().ToString("MMM d  HH:mm:ss");
    public string Heading => $"{Source}   ·   {Operation}";
    public string Result { get; init; } = State;
}

internal static class ActivityJournal
{
    private static readonly string Folder = Path.Combine(LocalSettings.Folder, "activity");
    public static string? Warning { get; private set; }

    public static ActivityEvent Start(string runtime, string operation, string target)
    {
        var entry = new ActivityEvent(Guid.NewGuid().ToString("N"), DateTimeOffset.UtcNow,
            "Setup", runtime, operation, target, "Running", Environment.ProcessId);
        Write(entry);
        return entry;
    }

    public static void Finish(ActivityEvent entry, string result) =>
        Write(entry with { Time = DateTimeOffset.UtcNow, State = result, Result = result });

    private static void Write(ActivityEvent entry)
    {
        try
        {
            Directory.CreateDirectory(Folder);
            var file = Path.Combine(Folder, entry.Time.ToString("yyyy-MM-dd") + ".jsonl");
            var line = JsonSerializer.Serialize(entry) + Environment.NewLine;
            for (int attempt = 0; ; attempt++)
            {
                try { File.AppendAllText(file, line); break; }
                catch (IOException) when (attempt < 4) { Thread.Sleep(10); }
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Warning = e.Message; }
    }

    public static ActivityEvent[] Read(string runtime, string filter)
    {
        var records = new Dictionary<string, ActivityEvent>();
        if (!Directory.Exists(Folder)) return [];
        foreach (var file in Directory.EnumerateFiles(Folder, "????-??-??.jsonl").OrderDescending().Take(7))
        {
            using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream);
            // Re-read a bounded tail so frequent CLI calls never stall the desktop.
            if (stream.Length > 1_048_576)
            {
                stream.Seek(-1_048_576, SeekOrigin.End);
                reader.ReadLine();
            }
            while (reader.ReadLine() is { } line)
            {
                try
                {
                    var row = JsonSerializer.Deserialize<ActivityEvent>(line);
                    if (row?.Id is null || row.Operation is null || row.Target is null ||
                        !string.Equals(runtime, row.Runtime, StringComparison.OrdinalIgnoreCase)) continue;
                    if (!records.TryGetValue(row.Id, out var old) || row.Time >= old.Time)
                        records[row.Id] = row with { Result = row.State };
                }
                catch (JsonException) { } // A concurrent writer may still be flushing.
            }
        }
        return records.Values.Where(row => $"{row.Target} {row.Heading} {row.State}".Contains(filter, StringComparison.OrdinalIgnoreCase))
            .OrderByDescending(row => row.Time).Take(250).Select(row =>
        {
            if (row.State != "Running") return row;
            try
            {
                using var process = Process.GetProcessById(row.ProcessId);
                if (process.StartTime.ToUniversalTime() <= row.Time.UtcDateTime)
                    return row with { Result = $"Running · {(int)(DateTimeOffset.UtcNow - row.Time).TotalSeconds}s" };
            }
            catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { }
            return row with { Result = "Interrupted" };
        }).ToArray();
    }
}
