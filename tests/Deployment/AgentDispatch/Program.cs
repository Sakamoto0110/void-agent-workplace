using System.Text;
using Vaw.Deployment;

var checks = 0;
void Denied(string label, Action test)
{
    try { test(); }
    catch (Exception e) when (e is InvalidDataException or UnauthorizedAccessException or FileNotFoundException)
    { checks++; return; }
    throw new Exception($"Accepted {label}.");
}
if (args is [var installedShell])
{
    var installed = Path.GetFullPath(installedShell);
    var runtime = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(installed)!, "../.."));
    Wire.Require(AgentInstallation.TrustedShell(installed, runtime) == installed, "Installed shell refused.");
    var other = Directory.CreateTempSubdirectory("vaw-shell-");
    try
    {
        Denied("another installation's shell", () => AgentInstallation.TrustedShell(installed, other.FullName));
        var path = Path.Combine(other.FullName, "tools", "powershell", "pwsh.exe");
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, "different binary");
        Denied("substituted installed shell", () => AgentInstallation.TrustedShell(path, other.FullName));
    }
    finally { other.Delete(true); }
}
foreach (bool workspace in new[] { true, false })
{
    var test = Directory.CreateTempSubdirectory("vaw-dispatch-").FullName;
    var root = Path.Combine(test, "VAW");
    var owner = workspace ? "suite" : "core";
    var directory = Path.Combine(test, workspace ? "Workspace" : "Core");
    Directory.CreateDirectory(root);
    Directory.CreateDirectory(directory);
    var runtime = new Store(root);
    var project = new Store(directory);
    var prefix = workspace ? "" : "Core/";
    var ids = workspace ? new[] { "core", "app" } : ["core"];
    var members = ids.Select(id => new AgentMember(id, id,
        workspace ? Path.Combine(directory, id) : directory)).ToArray();
    var registry = new Dictionary<string,object>();
    void Register(string id, string folder, bool group = false)
    {
        Directory.CreateDirectory(folder);
        var store = new Store(folder);
        const string selector = ".governance/state/activation.json";
        store.Put(selector, new { id, infrastructureRoot = root, projectPath = folder });
        registry.Add(id, new { type = group ? "workspace" : "project", activationPath = store.Resolve(selector),
            paused = false, skillsDisabled = false });
    }
    if (workspace) Register(owner, directory, true);
    foreach (var member in members) Register(member.Id, member.Root);
    var local = new AgentOwner("deployment/local/1", root, owner, workspace ? "workspace" : "project", directory, members);
    runtime.Put("registry/activations.json", new { schemaVersion = 1, activations = registry });
    runtime.Put("registry/deployment-host/current.json", new { schemaVersion = 1 });
    runtime.Put($"registry/deployment/{owner}.json", local);
    runtime.Put("installations/maintenance-window.json", new { status = "completed", admission = true });
    Directory.CreateDirectory(runtime.Resolve("policies/frozen-capabilities"));
    runtime.PutBytes("policies/deployment/owner-release", Encoding.UTF8.GetBytes(
        $"VAW deployment/1\nreleased\n54dd185229fc3960d0c48ff65e359c1e662421c5\n{root}\n"));
    const string config = ".governance/state/deployment-config/";
    var targets = members.Select(m => new Target(m.Id, Path.GetFileName(m.Root), "source", "owner/" + m.Id,
        "main", "merge", m.Id, [], [], ["win-x64"], ["Release"], ["test"], "offline test")).ToArray();
    var binding = new { contract = "deployment/github-cli/1", scope = owner, accountId = 1001,
        members = members.Select((m,i) => new HostedMember(m.Id, new(31 + i, "owner", m.Id), [], null, new())) };
    project.Put(config + "github.json", binding);
    project.PutBytes(config + "installation.ps1", "throw 'Hooks must not run during review'"u8.ToArray());
    var recipes = new[] { "github.json", "installation.ps1" }.Select(name =>
        new Recipe(prefix + config + name, project.Pin(config + name).Sha256)).ToArray();
    var policy = new Policy("deployment/1", owner, local.Mode, 1, targets, [new Consumer("test", ids)],
        recipes, 1, 30, Admission.RequiredEffects, ids);
    var request = new Request($"{owner.Length}-{owner}-release", 1, Wire.Hash(policy), 7, new('0',64),
        ids.Select(id => new Source(id, new('1',40), new('2',40), "1.0.0", "candidate")).ToArray());
    project.Put("policy.json", policy);
    project.Put("request.json", request);
    Dispatch Prepare(string action = "run", long account = 1001, string? selected = null)
        => new(root, owner, selected ?? directory, action, account, "policy.json", "request.json");
    Denied("wrong account", () => Prepare(account:1002));
    Denied("wrong root", () => Prepare(selected:root));
    Denied("missing previous attempt", () => Prepare("resume"));
    var first = Prepare();
    string digest = Wire.Hash(first.Plan);
    Wire.Require(Prepare().Plan == first.Plan && Wire.Bytes(first.Preview()).Length > 0, "Preview drift.");
    Denied("missing grant", () => first.CheckGrant(digest));
    void Install(ReviewedPlan plan, int hours = 12)
    {
        var now = DateTimeOffset.UtcNow;
        runtime.Put($"registry/deployment-host/approvals/{owner}/{Wire.Hash(plan)}.json",
            new AgentGrant(plan, "offline", now, now.AddHours(hours), Guid.NewGuid()), true);
    }
    Install(first.Plan, 25);
    Denied("unbounded approval", () => first.CheckGrant(digest));
    Install(first.Plan);
    Denied("changed preview", () => first.CheckGrant(new('0',64)));
    var grant = Prepare().CheckGrant(digest);
    Install(first.Plan);
    Denied("revoked approval", () => first.CheckGrant(digest, grant));
    first.CheckGrant(digest);
    runtime.Put("installations/maintenance-window.json", new { status = "pending", admission = false }, true);
    Denied("pause at admission", () => Prepare());
    Denied("pause during execution", () => first.CheckGrant(digest));
    runtime.Put("installations/maintenance-window.json", new { status = "completed", admission = true }, true);
    var control = new Store(runtime.Resolve("registry/deployment-host"));
    var scoped = new Store(workspace ? directory : test, control, workspace ? null : "Core");
    if (!workspace) Denied("access to a sibling", () => scoped.Resolve("VAW/registry/activations.json"));
    var prior = new Selection(7, new(owner, request.PolicyHash, new()));
    var journal = new Journal(scoped, prefix + ".governance", request.Key);
    using (var writer = new Writer(scoped))
        journal.Append(writer, new State { Policy = policy, Request = request, Prior = prior,
            Status = "AWAITING_APPROVAL", PreviousReleases = new() }, "test");
    Denied("repeat a started attempt", () => Prepare());
    var resumed = Prepare("resume");
    Wire.Require(resumed.Plan.JournalDigest == journal.Previous && resumed.Plan.Snapshot != null &&
        resumed.Plan.Snapshot != first.Plan.Snapshot, "Snapshot approval not separated.");
    Denied("run approval used for publication", () => resumed.CheckGrant(digest));
    Install(resumed.Plan);
    resumed.CheckGrant(Wire.Hash(resumed.Plan));
    Wire.Require(!resumed.Plan.Recovery && Prepare("rollback").Plan.Recovery, "Unbound recovery direction.");
    using (var writer = new Writer(scoped))
    {
        var recovering = journal.Latest!;
        recovering.Status = "RECOVERY_REQUIRED";
        recovering.Recovering = true;
        journal.Append(writer, recovering, "RECOVERY_REQUIRED");
    }
    var resumeRecovery = Prepare("resume");
    Wire.Require(resumeRecovery.Plan.Recovery, "Recovery resume lost its direction.");
    Denied("promotion approval used for recovery", () => resumeRecovery.CheckGrant(Wire.Hash(resumed.Plan)));
    using (var writer = new Writer(scoped))
    {
        var final = journal.Latest!;
        final.Recovering = false;
        final.Status = "ABORTED";
        journal.Append(writer, final, "ABORTED");
    }
    Wire.Require(Prepare("resume").Plan.JournalDigest == journal.Previous, "Terminal lease recovery blocked.");
    Denied("rollback of aborted attempt", () => Prepare("rollback"));
    project.PutBytes(config + "installation.ps1", "throw 'changed'"u8.ToArray(), true);
    Denied("recipe substitution", () => resumed.CheckGrant(Wire.Hash(resumed.Plan)));
    runtime.Put("policies/frozen-capabilities/deployment", "paused");
    Denied("hold", () => Prepare());
    Console.WriteLine($"PASS {owner} preview, independent grant, pause, revocation and journal-bound publication");
}
Console.WriteLine($"PASS {checks} denied actions");
