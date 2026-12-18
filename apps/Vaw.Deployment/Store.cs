using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

// All paths in a manifest are relative to a root selected by the trusted host.
// The laboratory also enforces the write boundary on the Windows access token.
public sealed class Store
{
    public string Root { get; }
    private readonly Store? recovery;
    private readonly string? project;
    internal bool Hosted => recovery != null;

    // All production installations share one writer and reservation index.
    // A standalone policy names its own directory relative to the parent,
    // without gaining access to any siblings of that project.
    internal Store(string root, Store recovery, string? project) : this(root)
    {
        if (project != null)
        {
            Relative(project);
            Wire.Require(!project.Contains('/'), "Expected one project directory.");
        }
        this.recovery = recovery;
        this.project = project;
    }

    public Store(string root)
    {
        Wire.Require(Path.IsPathFullyQualified(root) && Directory.Exists(root), "Absolute existing root required.");
        Root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        for (var dir = new DirectoryInfo(Root); dir != null; dir = dir.Parent)
            Wire.Require((dir.Attributes & FileAttributes.ReparsePoint) == 0 && !dir.Name.Equals(".local", StringComparison.OrdinalIgnoreCase),
                "Linked or disposable authority.");
    }

    public static void Relative(string path)
    {
        Wire.Require(!string.IsNullOrEmpty(path) && !Path.IsPathRooted(path) &&
            !path.Contains('\\') && path.Split('/').All(part => part.Length is > 0 and <= 255 &&
                part == part.Trim() && !part.EndsWith('.') && !part.Equals(".local", StringComparison.OrdinalIgnoreCase) &&
                !part.Equals(".git", StringComparison.OrdinalIgnoreCase) &&
                !Regex.IsMatch(part, @"(?i)^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)|[<>:""|?*\x00-\x1f]")),
                $"Untrusted deployment path '{path}'.");
    }

    public string Resolve(string path)
    {
        Relative(path);
        if (recovery != null && path.StartsWith("Recovery/deployment/", StringComparison.Ordinal))
            return recovery.Resolve(path);
        Wire.Require(project == null || path == project || path.StartsWith(project + "/", StringComparison.Ordinal),
            "Deployment input is outside the selected project.");
        var current = Root;
        foreach (var part in path.Split('/'))
        {
            current = Path.Combine(current, part);
            try
            {
                Wire.Require((File.GetAttributes(current) & FileAttributes.ReparsePoint) == 0, $"Linked path '{current}'.");
            }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
        }
        return current;
    }

    public bool Exists(string path) => File.Exists(Resolve(path));
    public T Read<T>(string path) => Wire.Parse<T>(File.ReadAllBytes(Resolve(path)));
    public void Check(FilePin pin)
    {
        var path = Resolve(pin.Path);
        Wire.Require(pin.Length > 0 && new FileInfo(path).Length == pin.Length &&
            Wire.FileHash(path) == pin.Sha256, $"Input changed at '{pin.Path}'.");
    }

    public FilePin Pin(string path)
    {
        var full = Resolve(path);
        return new(path, Wire.FileHash(full), new FileInfo(full).Length);
    }

    public void Put<T>(string path, T data, bool replace = false) => PutBytes(path, Wire.Bytes(data), replace);

    public void PutBytes(string path, byte[] bytes, bool replace = false)
    {
        var final = Resolve(path);
        Directory.CreateDirectory(Path.GetDirectoryName(final)!);
        var partial = final + "." + Guid.NewGuid().ToString("N") + ".pending";
        using (var output = new FileStream(partial, FileMode.CreateNew, FileAccess.Write, FileShare.None,
            16384, FileOptions.WriteThrough))
        {
            output.Write(bytes);
            output.Flush(true);
        }
        // Windows can reject an atomic replacement while a reader briefly has
        // the old file open. Retry only the same local rename, never an effect.
        for (int retry = 0; ; retry++)
        {
            try { File.Move(partial, Resolve(path), replace); break; }
            catch (Exception e) when (replace && retry < 5 &&
                e is IOException or UnauthorizedAccessException &&
                (e.HResult & 0xffff) is 5 or 32 or 33 && File.Exists(partial))
            { Thread.Sleep(20 << retry); }
        }
    }
}

// One serial writer per installation covers overlapping workspace membership and package
// coordinates. File ownership dies with the writer. An outstanding attempt survives it.
public sealed class Writer : IDisposable
{
    private readonly FileStream file;
    private readonly Store files;
    private const string Epoch = "Recovery/deployment/owner.json";
    private readonly string token = Guid.NewGuid().ToString("N");
    public Writer(Store files)
    {
        this.files = files;
        var path = files.Resolve("Recovery/deployment/writer.lock");
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        file = new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        try { files.Put(Epoch, token, true); }
        catch { file.Dispose(); throw; }
    }
    public void Guard() => Wire.Require(file.CanWrite && files.Read<string>(Epoch) == token, "Lost deployment lease.");
    public void Dispose() => file.Dispose();
}

public sealed class State
{
    public required Policy Policy { get; init; }
    public required Request Request { get; init; }
    public required Selection Prior { get; init; }
    public required Dictionary<string, Release?> PreviousReleases { get; init; }
    public string Status { get; set; } = "CREATED";
    public string Phase { get; set; } = "PREFLIGHT";
    public string? Error { get; set; }
    public string? Intent { get; set; }
    public int Retries { get; set; }
    public Dictionary<string, GitPlan> Plans { get; init; } = [];
    public Dictionary<string, Pull> Pulls { get; init; } = [];
    public Dictionary<string, Package> Candidates { get; init; } = [];
    public Dictionary<string, Package> Integrated { get; init; } = [];
    public Dictionary<string, Release> Releases { get; init; } = [];
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public Dictionary<string, Release>? Drafts { get; set; }
    public Dictionary<string, CheckRun[]> Checks { get; init; } = [];
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public Dictionary<string, CiWaitObservation>? CiWaits { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public DateTimeOffset? NextCiPollAt { get; set; }
    public Dictionary<string, string> Reversions { get; init; } = [];
    public Dictionary<string, string> Adoption { get; init; } = [];
    public Dictionary<string, string> Receipts { get; init; } = [];
    public Approval? Approval { get; set; }
    public long? SelectedGeneration { get; set; }
    public bool Recovering { get; set; }
    [JsonIgnore] public bool Terminal => Status is "COMPLETED" or "ABORTED" or "ROLLED_BACK" or "SUPERSEDED";
    [JsonIgnore] public Snapshot Target => new(Policy.Scope, Request.PolicyHash, Integrated);
}

public sealed record Transition(int Sequence, string Previous, DateTimeOffset At, string Event, State Data);
public sealed record Watermark(int Sequence, string Hash);
internal sealed record PendingWatermark(int Sequence, string Previous, string Hash);
public sealed record Reservation(string Owner, string[] Keys);

public sealed class Journal
{
    readonly Store files;
    readonly string path, address, marker, pending;
    string predecessor = "";
    public int Sequence { get; private set; }
    public string Previous { get; private set; } = "";
    public State? Latest { get; private set; }
    public Journal(Store files, string governance, string key)
    {
        Store.Relative(governance);
        Wire.Require(Regex.IsMatch(key, @"\A[a-z0-9][a-z0-9_-]{0,63}-[1-9][0-9]{0,3}\z"), "Invalid attempt key.");
        this.files = files;
        address = $"{governance}/state/deployments/{key}";
        path = $"{address}/events";
        string tag = Wire.Hash(address) + ".json";
        marker = "Recovery/deployment/watermarks/" + tag;
        pending = "Recovery/deployment/pending-watermarks/" + tag;
        var dir = files.Resolve(path);
        if (Directory.Exists(dir))
        {
            foreach (var file in Directory.EnumerateFiles(dir, "*.json").Order(StringComparer.Ordinal))
            {
                var name = $"{path}/{Sequence + 1:D8}.json";
                Wire.Require(files.Resolve(name) == file, "Journal gap.");
                var bytes = File.ReadAllBytes(file);
                var record = Wire.Parse<Transition>(bytes);
                Wire.Require(record.Previous == Previous && record.Sequence == Sequence + 1 &&
                    record.Data.Request.Key == key, "Invalid deployment history.");
                predecessor = Previous;
                Previous = Wire.Hash(record);
                if (files.Hosted)
                    Wire.Require(Wire.Sha(bytes) == Previous, "Noncanonical hosted deployment event.");
                Sequence++;
                Latest = record.Data;
            }
        }
        if (files.Hosted) _ = PendingCommit();
        else if (files.Exists(marker))
        {
            var anchor = files.Read<Watermark>(marker);
            Wire.Require(anchor.Sequence == Sequence && anchor.Hash == Previous ||
                anchor.Sequence + 1 == Sequence && files.Read<Transition>($"{path}/{Sequence:D8}.json").Previous == anchor.Hash,
                "Deployment journal differs from its last durable watermark.");
        }
        else Wire.Require(Sequence <= 1, "Missing deployment watermark.");
    }

    // A hosted checkout cannot establish its own history. Before publishing an
    // event, the installation records the digest of the exact bytes it will write.
    // A crash can leave the anchor one step behind, including at the first event.
    bool PendingCommit()
    {
        var anchor = files.Exists(marker) ? files.Read<Watermark>(marker) : new Watermark(0, "");
        if (anchor.Sequence == Sequence && anchor.Hash == Previous)
        {
            if (Sequence == 0 && files.Exists(pending))
                Wire.Require(files.Read<PendingWatermark>(pending) is { Sequence: 1, Previous: "" },
                    "Missing hosted deployment history.");
            return false;
        }
        Wire.Require(Sequence > 0 && anchor.Sequence == Sequence - 1 && anchor.Hash == predecessor &&
            files.Exists(pending) &&
            files.Read<PendingWatermark>(pending) == new PendingWatermark(Sequence, predecessor, Previous),
            "Hosted journal differs from the installation's pending or committed watermark.");
        return true;
    }

    void PrepareWrite(Writer writer)
    {
        writer.Guard();
        if (!files.Hosted) return;
        // Readers never repair state. A writer must finalize any interrupted
        // commit before replacing the single pending proof or releasing a lease.
        bool interrupted = PendingCommit();
        Wire.Require(!files.Exists($"{path}/{Sequence + 1:D8}.json") && (Sequence == 0 ||
            Wire.FileHash(files.Resolve($"{path}/{Sequence:D8}.json")) == Previous),
            "Hosted deployment journal changed after inspection.");
        if (interrupted) files.Put(marker, new Watermark(Sequence, Previous), true);
    }

    public void Append(Writer writer, State state, string action)
    {
        PrepareWrite(writer);
        var ev = new Transition(Sequence + 1, Previous, DateTimeOffset.UtcNow, action, state);
        var bytes = Wire.Bytes(ev);
        var digest = Wire.Sha(bytes);
        if (files.Hosted) files.Put(pending, new PendingWatermark(ev.Sequence, Previous, digest), true);
        files.PutBytes($"{path}/{ev.Sequence:D8}.json", bytes);
        predecessor = Previous;
        Previous = digest;
        Sequence = ev.Sequence;
        files.Put(marker, new Watermark(Sequence, Previous), true);
        Latest = state;
    }

    public void Reserve(Writer writer, State state)
    {
        PrepareWrite(writer);
        var keys = state.Policy.Members.SelectMany(m => new[] { "project:" + m.Id, "git:" + m.Remote,
            "package:" + m.Package, "source:" + m.Repository }).Append("scope:" + state.Policy.Scope)
            .Select(k => k.ToLowerInvariant()).Order(StringComparer.Ordinal).ToArray();
        var dir = files.Resolve("Recovery/deployment/reservations");
        if (Directory.Exists(dir))
            foreach (var file in Directory.EnumerateFiles(dir, "*.json"))
            {
                var other = files.Read<Reservation>($"Recovery/deployment/reservations/{Path.GetFileName(file)}");
                Wire.Require(other.Owner == address || !keys.Intersect(other.Keys).Any(), "A conflicting deployment requires reconciliation.");
            }
        files.Put($"Recovery/deployment/reservations/{Wire.Hash(address)}.json", new Reservation(address, keys), true);
    }

    public void Release(Writer writer)
    {
        PrepareWrite(writer);
        Wire.Require(Latest?.Terminal == true, "Unfinished deployment cannot release its reservation.");
        var key = $"Recovery/deployment/reservations/{Wire.Hash(address)}.json";
        if (files.Exists(key))
        {
            Wire.Require(files.Read<Reservation>(key).Owner == address, "Invalid resource reservation.");
            files.Put(key, new Reservation(address, []), true);
        }
    }
}
