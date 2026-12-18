using HostedTests;

var suites = new (string Name, Action Run)[]
{
    ("Authentication and transport", TransportTests.Run),
    ("GitHub CLI session, identity and transport", CliTransportTests.Run),
    ("Hosted journal interruption and provenance", WatermarkTests.Run),
    ("Git and pull requests", RepositoryTests.Run),
    ("Drafts, exact publication and recovery", ReleaseTests.Run),
    ("Actions and targeted reruns", ActionTests.Run),
    ("Workflow artifact identity and contents", ArtifactTests.Run),
    ("Dependent workflow dispatch and recovery", HandoffTests.Run),
    ("Hosted worker and release graph", WorkerTests.Run)
};
var failures = 0;
foreach (var (name, run) in suites)
{
    try
    {
        int start = Assert.Checks;
        run();
        Console.WriteLine($"PASS {name} ({Assert.Checks - start} assertions)");
    }
    catch (Exception error)
    {
        failures++;
        Console.Error.WriteLine($"FAIL {name} {error}");
    }
}
return failures == 0 ? 0 : 1;
