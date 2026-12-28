using Vaw.Data;

if (args is ["instance-child", var instanceFixture, var phase])
{
    InstanceCases.Child(instanceFixture, phase);
    return;
}
if (args is ["workflow", var workDir, var workflowQuestions])
{
    WorkflowRun.Run(Path.GetFullPath(workDir), workflowQuestions);
    return;
}
if (args is ["measure", var testLab, var questions, var output])
{
    await SearchRun.Measure(Path.GetFullPath(testLab), questions, output);
    return;
}
if (args is ["search", var labDirectory, var checkout])
{
    SearchRun.Prepare(Path.GetFullPath(labDirectory), Path.GetFullPath(checkout));
    return;
}
if (args is ["qualify", var destination, var runtime, var reportDir, var revision])
{
    BlockThree.Run(destination, runtime, reportDir, revision);
    return;
}
if (args is ["demo", var path, ..])
{
    if (Directory.Exists(path) || File.Exists(path)) throw new IOException("Choose an unused laboratory directory.");
    Demo(Path.GetFullPath(path), args.Skip(2));
    return;
}
if (args is ["child", var location, var mode])
{
    Cases.Child(location, mode);
    return;
}
if (args is ["micro"])
{
    GatewayMicro.Run();
    return;
}
if (args is not (["test"] or ["blocks"] or ["instances"] or ["bench"] or ["compare"] or ["retrieve", _, _] or ["workspace", _]))
    throw new ArgumentException("Use test, blocks, instances, search <new directory> <checkout>, measure <lab> <questions> <new file>, retrieve <lab> <question file>, workflow <temporary directory> <question file>, workspace <sandbox>, bench, micro, compare, demo <new directory> [<run directory> ...] or qualify <new directory> <runtime> <run directory> <revision>.");

var temp = Directory.CreateTempSubdirectory("vaw-data-");
try
{
    if (args is ["instances"]) InstanceCases.Run(temp.FullName);
    else if (args is ["blocks"]) DocumentBlocksCases.Run(temp.FullName);
    else if (args is ["workspace", var sandbox]) WorkspaceRun.Run(temp.FullName, Path.GetFullPath(sandbox));
    else if (args is ["retrieve", var snapshot, var fixture]) ContextRun.Run(temp.FullName, snapshot, fixture);
    else if (args[0] == "bench") Benchmark.Run(temp.FullName);
    else if (args[0] == "compare") Benchmark.Compare(temp.FullName);
    else await Cases.Run(temp.FullName);
}
finally
{
    if (temp.Parent?.FullName == Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.GetTempPath())) &&
        temp.Name.StartsWith("vaw-data-", StringComparison.Ordinal) && temp.LinkTarget == null)
        temp.Delete(true);
}

static void Demo(string root, IEnumerable<string> reports)
{
    using var global = new DataStore(Path.Combine(root, "databases"));
    using var pool = new WriteRing(global, 5, 8, 262144, TimeSpan.FromSeconds(5));
    DomainCases.Run(e =>
    {
        if (!pool.TryEnqueue(e) || !pool.FlushOne(true)) throw new InvalidOperationException();
    }, global.Db);
    foreach (string key in new[] { "team", "standalone" })
    {
        using var local = new DataStore(Path.Combine(root, key, ".governance", "databases"), key);
        using var ring = new WriteRing(local, 3, 8, 262144, TimeSpan.FromSeconds(5));
        var trace = Cases.Log(key + "-trace") with { InstallationId = key, OperationId = "op-domain" };
        if (!ring.TryEnqueue(trace) || !ring.FlushOne(true)) throw new InvalidOperationException();
        if (!pool.TryEnqueue(trace with { Id = key + "-summary" })) throw new InvalidOperationException();
        if (local.Db.Value("PRAGMA integrity_check") != "ok") throw new InvalidDataException();
    }
    var expired = Cases.Log("late") with { ExpiresAt = Cases.Epoch + 5000 };
    if (!pool.TryEnqueue(expired) || !pool.FlushOne(true)) throw new InvalidOperationException();
    Console.WriteLine($"Queue example: {global.Encode(expired)}");
    foreach (string input in reports)
    {
        var report = new DirectoryInfo(input);
        var metrics = Telemetry.Import(Path.Combine(report.FullName, "metrics.js"), report.Name, "vaw").ToArray();
        long before = global.Count();
        for (int i = 0; i < 2; i++)
        {
            foreach (var chunk in metrics.Chunk(8))
            {
                if (!pool.TryEnqueueBatch(chunk) || !pool.FlushOne(true)) throw new InvalidOperationException();
            }
            if (global.Count() != before + metrics.Length) throw new InvalidDataException("Unexpected replay count.");
        }
        Console.WriteLine($"PASS {report.Name} imported twice, {metrics.Length} distinct events.");
    }
    if (global.Db.Value("PRAGMA integrity_check") != "ok" ||
        global.Db.Value("SELECT count(*) FROM buffer_timeouts") != "1" ||
        global.Db.Value("SELECT count(*) FROM logs WHERE event_id='late'") != "0") throw new InvalidDataException();
    Console.WriteLine($"PASS {global.Count()} events, one global pool (5), two local pools (3 each).");
}
