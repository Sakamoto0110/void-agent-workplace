using System.Diagnostics;
using System.Text.Json;
using Vaw.Deployment;

// All repositories here are freshly generated, inert fixtures. Supply an empty new test directory.
if (args.Length != 1 || !Path.IsPathFullyQualified(args[0]) || Path.Exists(args[0]))
    throw new ArgumentException("Provide a fresh absolute directory in test storage.");
var root = Directory.CreateDirectory(args[0]).FullName;
var git = OperatingSystem.IsWindows()
    ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "cmd", "git.exe")
    : "/usr/bin/git";
var started = DateTime.UtcNow;
var rows = new List<object>();
int checks = 0;
void Require(bool ok, string test)
{
    if (!ok) throw new InvalidOperationException(test);
    checks++;
}
void Refused(Action attempt, string test)
{
    try { attempt(); }
    catch (InvalidOperationException e)
    {
        Console.WriteLine($"{test} refused. {e.Message}");
        checks++;
        return;
    }
    throw new InvalidOperationException("Unsafe acceptance of " + test);
}

string Run(string at, params string[] arguments)
{
    var start = new ProcessStartInfo(git)
    {
        WorkingDirectory = at, UseShellExecute = false,
        RedirectStandardOutput = true, RedirectStandardError = true, CreateNoWindow = true
    };
    foreach (string name in start.Environment.Keys.Where(n => n.StartsWith("GIT_", StringComparison.OrdinalIgnoreCase)).ToArray())
        start.Environment.Remove(name);
    start.Environment["GIT_ALLOW_PROTOCOL"] = "file";
    start.Environment["GIT_CONFIG_GLOBAL"] = OperatingSystem.IsWindows() ? "NUL" : "/dev/null";
    start.Environment["GIT_CONFIG_NOSYSTEM"] = "1";
    start.Environment["GIT_TERMINAL_PROMPT"] = "0";
    start.Environment["HOME"] = root;
    foreach (var value in new[] { "-c", "user.name=Test operator", "-c", "user.email=example@example.invalid",
        "-c", "core.hooksPath=/dev/null", "-c", "core.autocrlf=false", "-c", "gc.auto=0" }.Concat(arguments))
        start.ArgumentList.Add(value);
    using var p = Process.Start(start)!;
    var stderr = p.StandardError.ReadToEndAsync();
    var output = p.StandardOutput.ReadToEndAsync();
    if (!p.WaitForExit(60_000)) { p.Kill(entireProcessTree: true); throw new TimeoutException(); }
    if (p.ExitCode != 0) throw new Exception(stderr.Result);
    return output.Result.TrimEnd('\r', '\n');
}

string WriteCommit(string repository, string name, string contents)
{
    File.WriteAllText(Path.Combine(repository, name), contents);
    Run(repository, "add", "--", name);
    Run(repository, "commit", "-qm", $"Change {name}");
    return Run(repository, "rev-parse", "HEAD");
}

void Init(string path, bool bare, string variant)
{
    var meta = Directory.CreateDirectory(bare ? path : Path.Combine(path, ".git"));
    File.WriteAllText(Path.Combine(meta.FullName, "HEAD"), "ref: refs/heads/main\n");
    Run(path, "init", "-q", "--template=", bare ? "--bare" : "--quiet", variant);
}

// Independent fixture transport. The AppContainer has no permission to start the
// MSYS transport shell, so transfer a bundle and compare-and-swap a synthetic ref.
void MoveFixtureHead(string from, string to, string previous)
{
    var bundle = "../seed-" + Guid.NewGuid().ToString("N") + ".bundle";
    Run(from, "bundle", "create", bundle, "HEAD");
    Run(to, "bundle", "unbundle", bundle);
    Run(to, "update-ref", "refs/heads/main", Run(from, "rev-parse", "HEAD"), previous);
}

void FixtureClone(string remote, string to)
{
    var head = Run(remote, "rev-parse", "HEAD");
    Init(to, false, head.Length == 64 ? "--object-format=sha256" : "--object-format=sha1");
    MoveFixtureHead(remote, to, new string('0', head.Length));
    Run(to, "read-tree", "-u", "-m", "HEAD");
}

string Advance(string dir, string remote, string name, string contents)
{
    var clone = Path.Combine(dir, "actor-" + Guid.NewGuid().ToString("N"));
    FixtureClone(remote, clone);
    var prior = Run(clone, "rev-parse", "HEAD");
    var next = WriteCommit(clone, name, contents);
    MoveFixtureHead(clone, remote, prior);
    return next;
}

foreach (var scenario in new[] { "merge", "squash", "rebase", "conflict", "drift", "sha256", "second-parent" })
{
    var dir = Directory.CreateDirectory(Path.Combine(root, scenario)).FullName;
    var source = Path.Combine(dir, "source");
    var remote = Path.Combine(dir, "remote.git");
    var variant = scenario == "sha256" ? "--object-format=sha256" : "--object-format=sha1";
    Init(source, false, variant);
    Init(remote, true, variant);
    var initial = WriteCommit(source, "library.txt", "version one\n");
    MoveFixtureHead(source, remote, new string('0', initial.Length));
    var first = WriteCommit(source, "library.txt", "version two\n");
    var head = WriteCommit(source, "editor.txt", "needs version two\n");
    var stable = Advance(dir, remote, "unrelated.txt", "earlier unrelated work\n");
    var cleanClient = Path.Combine(dir, "clean");
    FixtureClone(remote, cleanClient);
    var unchanged = new GitDelivery(root, cleanClient, remote);
    var clean = unchanged.Prepare("main", "topic/idle", stable, "merge", "unchanged");
    Require(unchanged.Observe(clean).Integrated && unchanged.VerifyRecovered(clean), "Unchanged member");
    File.WriteAllText(Path.Combine(source, "editor.txt"), "pending tracked work\n");
    File.WriteAllText(Path.Combine(source, "draft.txt"), "untracked work\n");
    var before = Run(source, "status", "--porcelain=v1");
    var provider = new GitDelivery(root, source, remote);
    Require(provider.ResolveSource("main") == head, "Local source ref");
    var strategy = scenario is "merge" or "squash" or "rebase" ? scenario : "merge";
    var plan = provider.Prepare("main", "topic/vaw-test", head, strategy, "delivery-1");
    var roundTrip = JsonSerializer.Deserialize<GitPlan>(JsonSerializer.Serialize(plan))!;
    Require(plan.BaseSha == stable && plan.SourceSha == head && plan.Commits.SequenceEqual([first, head]),
        "Full ordered candidate and remote base");
    Require(plan.IntegratedCommits.Length == (strategy == "rebase" ? 2 : 1), "Integrated commits");
    Require(plan.ObjectFormat == (scenario == "sha256" ? "sha256" : "sha1"), "Object format");
    Require(!provider.Observe(plan).Pushed && provider.VerifyRecovered(plan), "Prior state");
    Refused(() => provider.Integrate(plan), "Integration before push");
    Refused(() => provider.Push(plan with { IntegratedSha = initial }), "Modified integration receipt");
    Refused(() => provider.Push(plan with { TopicBranch = "other-topic" }), "Cross-branch receipt");
    Require(provider.Push(plan) == head, "Pushed exact topic");
    Require(Run(remote, "rev-parse", "refs/heads/main") == stable, "Push preserves base");
    Require(provider.Push(plan) == head, "Push replay");
    if (scenario == "drift")
    {
        var drifted = Advance(dir, remote, "later.txt", "different contributor\n");
        Refused(() => provider.Integrate(plan), "Stale base");
        Require(Run(remote, "rev-parse", "refs/heads/main") == drifted, "Base protected");
        Refused(() => provider.Prepare("main", "topic/vaw-test", first, "merge", "collision"), "Different topic");
        Refused(() => provider.Prepare("main", "main", head, "merge", "collision"), "Direct update");
        Refused(() => provider.Prepare("main", "../invalid", head, "merge", "escape"), "Invalid ref");
        Refused(() => new GitDelivery(source, source, remote), "Remote outside permitted root");
        var hooks = Directory.CreateDirectory(Path.Combine(remote, "hooks")).FullName;
        File.WriteAllText(Path.Combine(hooks, "pre-receive"), "# inert test file");
        Refused(() => provider.Observe(plan), "Hook in bare repository");
        File.Move(Path.Combine(hooks, "pre-receive"), Path.Combine(hooks, "pre-receive.sample"));
        var sentinel = Path.Combine(dir, "denied");
        File.WriteAllText(sentinel, "do not touch");
        Run(source, "config", "--local", "url." + sentinel + ".insteadOf", remote);
        Refused(() => provider.Push(plan), "Local URL redirection");
        Require(File.ReadAllText(sentinel) == "do not touch", "Sentinel intact");
        rows.Add(new { scenario, plan, drifted });
        continue;
    }
    Require(provider.Integrate(plan) == plan.IntegratedSha, "Exact result");
    Require(Run(remote, "rev-parse", "refs/heads/main^{tree}") == plan.TreeSha, "Actual integrated tree");
    Require(Run(remote, "rev-list", "--first-parent", "--reverse", stable + "..refs/heads/main")
        .Replace("\r", "").Split('\n').SequenceEqual(plan.IntegratedCommits), "Observed first-parent integration");
    for (var index = 0; index < plan.IntegratedCommits.Length; index++)
        Require(Run(remote, "show", "-s", "--format=%P", plan.IntegratedCommits[index])
            .Split(' ').SequenceEqual(plan.IntegratedParents[index]), "Exact integrated parents");
    Require(Run(remote, "show", "main:library.txt") == "version two" &&
        Run(remote, "show", "main:editor.txt") == "needs version two", "Integrated change content");
    Require(Run(remote, "show", "main:unrelated.txt") == "earlier unrelated work", "Preserved unrelated base");
    // An empty replacement source and different stage cache simulate losing the previous client process.
    var emptyClient = Path.Combine(dir, "fresh");
    Init(emptyClient, false, variant);
    var resumed = new GitDelivery(root, emptyClient, remote);
    var applied = resumed.Observe(roundTrip);
    Require(applied.Integrated && !applied.Reverted && !resumed.VerifyRecovered(roundTrip), "Recovered merge");
    Require(resumed.Integrate(roundTrip) == plan.IntegratedSha, "No duplicate integration");
    if (scenario=="second-parent")
    {
        var redirected = Run(remote,"commit-tree",plan.TreeSha,"-p",stable,"-p",plan.IntegratedSha,
            "-m","Preserve an integration as a second parent");
        Run(remote,"update-ref","refs/heads/main",redirected,plan.IntegratedSha);
        Refused(()=>resumed.Observe(roundTrip),"Do not infer absence from the first-parent chain");
        Refused(()=>resumed.Rollback(roundTrip),"Ambiguous recovery must stop");
        Require(Run(remote,"rev-parse","main")==redirected,"Preserve changed ancestry");
        rows.Add(new {scenario,plan,redirected});
        continue;
    }
    if (scenario == "conflict")
    {
        var conflicting = Advance(dir, remote, "library.txt", "version three\n");
        Refused(() => resumed.Rollback(roundTrip), "Conflict during compensation");
        Require(Run(remote, "rev-parse", "refs/heads/main") == conflicting &&
                Run(remote, "show", "main:library.txt") == "version three", "Conflicting work preserved");
        rows.Add(new { scenario, plan, conflicting });
        continue;
    }
    var later = Advance(dir, remote, "later.txt", "legitimate later commit\n");
    var reversal = resumed.Rollback(roundTrip);
    var observed = new GitDelivery(root, source, remote);
    Require(observed.VerifyRecovered(plan), "Fresh recovery confirmation");
    Require(observed.Rollback(plan) == reversal, "No duplicate rollback");
    Require(Run(remote, "rev-parse", "refs/heads/main^") == later, "Later changes preserved in history");
    Require(Run(remote, "show", "main:library.txt") == "version one" &&
        Run(remote, "show", "main:later.txt") == "legitimate later commit", "Recovered stable plus later work");
    Require(Run(remote, "diff", "--name-only", stable, reversal) == "later.txt", "Only later effects remain");
    Require(Run(remote, "rev-parse", "refs/heads/topic/vaw-test") == head, "Topic preserved");
    Require(Run(source, "status", "--porcelain=v1") == before &&
        File.ReadAllText(Path.Combine(source, "draft.txt")) == "untracked work\n" &&
        File.ReadAllText(Path.Combine(source, "editor.txt")) == "pending tracked work\n", "Pending work preserved");
    var last = Advance(dir, remote, "after.txt", "later after rollback\n");
    Require(observed.VerifyRecovered(plan) && observed.Rollback(plan) == reversal &&
        Run(remote, "rev-parse", "main") == last, "Replay preserves newer contribution");
    rows.Add(new { scenario, plan, later, reversal, last });
    Console.WriteLine($"Passed {scenario}. {checks} checks so far.");
}
File.WriteAllText(Path.Combine(root, "git-results.json"),
    JsonSerializer.Serialize(new { started, finished = DateTime.UtcNow, checks, rows }, new JsonSerializerOptions { WriteIndented = true }));
Console.WriteLine($"PASS {checks} Git provider assertions");
