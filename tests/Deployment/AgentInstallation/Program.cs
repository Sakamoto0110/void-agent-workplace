using System.Diagnostics;
using System.Text;
using Vaw.Deployment;

// The GitHub side is in memory. All hook calls use the real installation
// adapter, real PowerShell processes and an isolated repository and consumer.
bool waitOnly = args is [_, "--wait-only"];
bool rollbackWait = args is [_, "--rollback-wait"];
if (args.Length != 1 && !waitOnly && !rollbackWait) throw new ArgumentException("Supply the trusted PowerShell 7 executable.");
var directory = Directory.CreateTempSubdirectory("vaw-installation-");
var files = new Store(directory.FullName);
const string governance = "Catalog/.governance";
const string state = governance + "/state/catalog";
const string assets = governance + "/state/deployment-assets";
string recipe = AgentInstallation.RecipePath(governance);
files.PutBytes(recipe, File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "installation.ps1")));
var pin = files.Pin(recipe);
var approvalRoot = files.Resolve("test-runtime");
Directory.CreateDirectory(Path.Combine(approvalRoot, "policies", "frozen-capabilities"));
files.PutBytes("test-runtime/policies/deployment/owner-release", Encoding.UTF8.GetBytes(
    $"VAW deployment/1\nreleased\n54dd185229fc3960d0c48ff65e359c1e662421c5\n{approvalRoot}\n"));

string Git(params string[] arguments)
{
    var start = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
        "Git", "cmd", "git.exe"))
    {
        WorkingDirectory = files.Resolve("Catalog"), UseShellExecute = false, CreateNoWindow = true,
        RedirectStandardOutput = true, RedirectStandardError = true
    };
    start.Environment.Clear();
    start.Environment["SystemRoot"] = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
    start.Environment["GIT_CONFIG_NOSYSTEM"] = "1";
    start.Environment["GIT_CONFIG_GLOBAL"] = "NUL";
    start.Environment["GIT_ALLOW_PROTOCOL"] = "none";
    foreach (var a in new[] { "-c", "user.name=Laboratory", "-c", "user.email=test@example.invalid",
        "-c", "core.hooksPath=NUL" }.Concat(arguments)) start.ArgumentList.Add(a);
    using var p = Process.Start(start)!;
    string output = p.StandardOutput.ReadToEnd();
    string error = p.StandardError.ReadToEnd();
    p.WaitForExit();
    Wire.Require(p.ExitCode == 0, error);
    return output.Trim();
}

void Reject<T>(Action body) where T : Exception
{
    try { body(); }
    catch (T) { return; }
    throw new Exception("Expected " + typeof(T).Name);
}

Git("init", "--quiet", "--initial-branch=candidate");
var v1 = new { version = "1.0", entries = new[] { "one" } };
files.Put("Catalog/catalog.json", v1);
Git("add", "--", "catalog.json");
Git("commit", "-qm", "prior");
string old = Git("rev-parse", "HEAD"), oldTree = Git("rev-parse", "HEAD^{tree}");
files.Put("Catalog/catalog.json", new { version = "2.0", entries = new[] { "one", "two" } }, true);
Git("add", "--", "catalog.json");
Git("commit", "-qm", "candidate");
string head = Git("rev-parse", "HEAD"), tree = Git("rev-parse", "HEAD^{tree}");
files.Put("Catalog/catalog.json", "local uncommitted work", true);

var member = new Target("catalog", "Catalog", "candidate", "sample/catalog", "main", "merge", "catalog",
    [], [new("catalog-format", "check", "catalog.yml")], ["windows-x64"], ["Release"], ["catalog-format"]);
var consumer = new Consumer("reader", ["catalog"]);
var policy = new Policy("deployment/1", "catalog", "project", 1, [member], [consumer],
    [new(recipe, pin.Sha256)], 0, 30, Admission.RequiredEffects, ["catalog"]);
files.Put(assets + "/prior/catalog.json", v1);
files.Put(assets + "/prior/proof.json", new { old, oldTree });
var priorAsset = files.Pin(assets + "/prior/catalog.json");
var priorProof = new BuildProof("catalog", old, oldTree, "PowerShell", "windows-x64", "Release", member.Tests,
    files.Pin(assets + "/prior/proof.json"), [priorAsset], new());
var package = new Package("catalog", "1.0", old, oldTree, [priorProof]);
var prior = new Selection(1, new(policy.Scope, Wire.Hash(policy), new() { ["catalog"] = package }));
files.Put(state + "/current.json", prior);
files.Put(state + "/closed.json", false);
files.Put(state + "/reader.json", new { generation = 1, priorAsset.Path });
files.Put(state + "/approved/" + prior.Snapshot.Identity + ".json", prior.Snapshot.Identity);
var request = new Request("catalog-release", 1, Wire.Hash(policy), 1, prior.Snapshot.Identity,
    [new("catalog", head, old, "2.0", "delivery/catalog")]);
var approval = new HostedDeploymentApproval(approvalRoot, policy.Scope, Wire.Hash(request), Wire.Hash("test"));
bool revoked = false;
Approval? publish = null;
AgentInstallation Open(string hash) => new(files, policy, request, approval,
    reason => { if (revoked) throw new UnauthorizedAccessException(reason); }, _ => publish, hash, governance, args[0]);

Environment.SetEnvironmentVariable("GH_TOKEN", "test-must-not-be-inherited");
Environment.SetEnvironmentVariable("GITHUB_TOKEN", "test-must-not-be-inherited");
Reject<InvalidDataException>(() => Open(Wire.Hash("unapproved")));
Reject<InvalidDataException>(() => new AgentInstallation(files, policy, request, approval, _ => {}, _ => null,
    pin.Sha256, governance, files.Resolve("Catalog/pwsh.exe")));
using var stop = new CancellationTokenSource();
var cancelled = new AgentInstallation(files, policy, request, approval, _ => {}, _ => null,
    pin.Sha256, governance, args[0], stop.Token);
cancelled.Guard(policy, request, "run");
stop.Cancel();
Reject<OperationCanceledException>(() => cancelled.Selected());
var host = Open(pin.Sha256);
Reject<UnauthorizedAccessException>(() => host.Selected());
Reject<UnauthorizedAccessException>(() => host.Guard(policy, request with { Id = "another" }, "run"));
host.Guard(policy, request, "run");
Reject<UnauthorizedAccessException>(() => host.SetBarrier(true));
revoked = true;
Reject<UnauthorizedAccessException>(() => host.Selected());
revoked = false;
files.Put("test-runtime/policies/frozen-capabilities/deployment", "held");
Reject<UnauthorizedAccessException>(() => host.Selected());
File.Delete(files.Resolve("test-runtime/policies/frozen-capabilities/deployment"));
File.AppendAllText(files.Resolve(recipe), "# Changed recipe\n");
Reject<InvalidDataException>(() => host.Selected());
files.PutBytes(recipe, File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "installation.ps1")), true);
publish = new(policy.Scope, request.Key, Wire.Hash("different"), request.PolicyHash, "lab");
Reject<InvalidDataException>(() => host.GetApproval(prior.Snapshot));
publish = null;
Console.WriteLine("PASS admission, shell path, cancellation, revocation, freeze, recipe drift and wrong approval");

var destination = new Remote(host, package, head, old, tree);
var coordinator = new Coordinator(files, governance, destination);
State Step(string action, string expected)
{
    var revision = new Journal(files, governance, request.Key).Previous;
    var result = coordinator.Execute(policy, request, action, revision);
    Wire.Require(result.Status == expected, $"Expected {expected}, observed {result.Status} at {result.Phase}: {result.Error}");
    Console.WriteLine($"PASS {result.Status} at {result.Phase}");
    return result;
}
const string waitFile = state + "/build-wait.json";
var plan = destination.Prepare("main", "delivery/catalog", head, "merge", "test");
foreach (var mode in new[] { "candidate", "wrong-tree", "wrong-nonce", "empty" })
{
    files.Put(waitFile, mode, true);
    var integrated = mode != "candidate";
    host.Guard(policy, request, integrated ? "qualify-integrated/catalog" : "qualify-candidate/catalog");
    Reject<InvalidDataException>(() => host.Build(member, plan, integrated, new Dictionary<string, Package>()));
}
Console.WriteLine("PASS candidate, stale and malformed build wait replies refused");
files.Put(waitFile, "integrated", true);
var pending = Step("run", "BUILD_PENDING");
Wire.Require(pending.Intent == null && !pending.Terminal && pending.Approval == null &&
    pending.Receipts["merge/catalog"] == destination.Merged && !pending.Receipts.ContainsKey("qualify-integrated/catalog") &&
    pending.Integrated.Count == 0 && pending.Releases.Count == 0 && destination.CurrentRelease(member).Version == "1.0",
    "A local wait changed the public channel or confirmed an unavailable package.");
var stale = new Journal(files, governance, request.Key).Previous;
destination.Host = Open(pin.Sha256);
coordinator = new Coordinator(files, governance, destination);
var stillPending = Step("resume", "BUILD_PENDING");
Wire.Require(stillPending.Intent == null && stillPending.Approval == null && stillPending.Integrated.Count == 0 &&
    stillPending.Receipts.Count == pending.Receipts.Count, "A repeated wait changed the receipts.");
Reject<InvalidDataException>(() => coordinator.Execute(policy, request, "resume", stale));
Reject<InvalidDataException>(() => coordinator.Execute(policy, request, "retry"));
if (rollbackWait)
{
    var restored = Step("rollback", "ROLLED_BACK");
    Wire.Require(restored.Approval == null && restored.Releases.Count == 0 && destination.MergeCount == 1 &&
        destination.VerifyRecovered(plan) && destination.CurrentRelease(member).Version == "1.0" &&
        !destination.BarrierClosed() && destination.Selected() is { Generation: 1 } original &&
        original.Snapshot.Identity == prior.Snapshot.Identity, "Wait rollback did not preserve the prior selection.");
    Console.WriteLine("PASS explicit rollback while waiting for integrated artifacts");
    return;
}
File.Delete(files.Resolve(waitFile));
var waiting = Step("resume", "AWAITING_APPROVAL");
Wire.Require(destination.CurrentRelease(member).Version == "1.0" &&
    waiting.Approval == null && waiting.Releases.Count == 0 && destination.MergeCount == 1 &&
    waiting.Candidates.Single().Value.Commit == head && waiting.Integrated.Single().Value.Commit == destination.Merged,
    "Wrong source or premature publication.");
Console.WriteLine("PASS durable build wait, stale resume refusal, single merge and independent approval gate");
if (waitOnly) return;
publish = new(policy.Scope, request.Key, waiting.Target.Identity, request.PolicyHash, "local test");
destination.Host = Open(pin.Sha256);
var completed = Step("resume", "COMPLETED");
Wire.Require(completed.SelectedGeneration == 2 && destination.Using(consumer, new(2, completed.Target)),
    "The reader did not adopt generation 2.");
files.Put(state + "/reader.json", new { generation = 2, priorAsset.Path }, true);
Wire.Require(!destination.Using(consumer, new(2, completed.Target)), "Stale effective bytes should be rejected.");
destination.Host = Open(pin.Sha256);
var recovered = Step("rollback", "ROLLED_BACK");
Wire.Require(recovered.SelectedGeneration == 3 && destination.Using(consumer, prior with { Generation = 3 }) &&
    !destination.BarrierClosed() && files.Read<string>("Catalog/catalog.json") == "local uncommitted work",
    "Effective rollback or pending work preservation failed.");
files.Put(assets + "/prior/catalog.json", "tampered", true);
Reject<InvalidDataException>(() => destination.CheckRecoverable(prior));
Console.WriteLine("PASS effective adoption, rollback, tampering and pending work preservation");

sealed class Remote(AgentInstallation installation, Package prior, string head, string basis, string tree)
    : IEffects, IRepository
{
    public AgentInstallation Host { get; set; } = installation;
    public readonly string Merged = Wire.Hash("hosted commit")[..40];
    bool pushed, integrated, reverted;
    Release release = Published(prior);
    string operation = "";
    void Check(string expected) => Wire.Require(operation == expected, "Unexpected effect authority " + operation);
    public void Guard(Policy p, Request r, string action)
    {
        Host.Guard(p, r, action);
        operation = action;
    }
    public Package Build(Target m, GitPlan g, bool i, IReadOnlyDictionary<string, Package> d) => Host.Build(m, g, i, d);
    public void CheckRecoverable(Selection s) => Host.CheckRecoverable(s);
    public Approval? GetApproval(Snapshot s) => Host.GetApproval(s);
    public Selection Selected() => Host.Selected();
    public void Select(long expected, Snapshot s) => Host.Select(expected, s);
    public void SetBarrier(bool closed) => Host.SetBarrier(closed);
    public bool BarrierClosed() => Host.BarrierClosed();
    public void Adopt(Consumer c, Selection s) => Host.Adopt(c, s);
    public bool Using(Consumer c, Selection s) => Host.Using(c, s);
    public void VerifyActivation(Selection s) => Host.VerifyActivation(s);
    public IRepository Git(Target m) => this;
    public Pull EnsurePull(Target m, GitPlan g) => InspectPull(m,g);
    public Pull InspectPull(Target m, GitPlan g) => new("1", head, basis, "ready");
    public CheckRun[] Checks(Target m, GitPlan g, int retry, bool i, CancellationToken t, Pull? p, CheckRun[]? last)
    {
        Check($"ci/{(i ? "post" : "pre")}/catalog/{retry}");
        var check = m.Checks.Single();
        return [new(check.Name, check.Publisher, check.Workflow, i ? "2" : "1", 1,
            i ? Merged : head, basis, "success", "offline")];
    }
    public Release CurrentRelease(Target m) => release;
    public Release? FindRelease(Target m, string version) => release.Version == version ? release : null;
    public void Publish(Target m, Package p) { Check("publish/catalog"); release = Published(p); }
    public void RestoreRelease(Target m, Package p, Release? previous)
    {
        Check("recover/release/catalog");
        release = previous!;
    }
    static Release Published(Package p) => new(p.Id, p.Version, "v" + p.Version, p.Commit, p.Digest,
        p.Builds.Single().Artifacts.ToDictionary(x => Path.GetFileName(x.Path), x => x.Sha256), "published");
    public string ResolveSource(string branch) => head;
    public GitPlan Prepare(string b, string topic, string sha, string method, string operation) =>
        new(b, topic, method, operation, basis, sha, [sha], [Merged], Merged, tree);
    public string Push(GitPlan p) { pushed = true; return head; }
    public GitObservation Observe(GitPlan p) =>
        new(integrated && !reverted ? Merged : basis, pushed ? head : null, pushed, integrated, reverted, null);
    public int MergeCount { get; private set; }
    public string Integrate(GitPlan p) { Check("merge/catalog"); MergeCount++; integrated = true; return Merged; }
    public string Rollback(GitPlan p) { Check("recover/git/catalog"); reverted = true; return basis; }
    public bool VerifyRecovered(GitPlan p) => reverted;
}
