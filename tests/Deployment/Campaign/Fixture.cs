using Vaw.Deployment;
using System.Text;

namespace Campaign;

public sealed record Remote(string Base, string Source, string? Topic = null, string? Applied = null,
    string? Revert = null, string? Later = null);

public sealed class SyntheticGit(Store store, Target m, Action<string> point) : IRepository
{
    string FileName => $"git/{m.Id}.json";
    public Remote Read() => store.Read<Remote>(FileName);
    public void Save(Remote remote) => store.Put(FileName, remote, true);
    public string ResolveSource(string branch) => Read().Source;
    public GitPlan Prepare(string baseBranch, string topic, string sha, string method, string id)
    {
        var remote = Read();
        var result = Wire.Hash(new { remote.Base, sha, method });
        return new(baseBranch, topic, method, id, remote.Base, sha, [sha], [result], result, Wire.Hash(result));
    }
    public GitObservation Observe(GitPlan p)
    {
        var r = Read();
        return new(r.Base, r.Topic, r.Topic == p.SourceSha, r.Applied == p.IntegratedSha, r.Revert != null, r.Revert);
    }
    public string Push(GitPlan p)
    {
        var r = Read();
        Wire.Require(r.Topic == null || r.Topic == p.SourceSha, "Topic changed.");
        if (r.Topic == null)
        {
            Save(r with { Topic = p.SourceSha });
            point("pushed/" + m.Id);
        }
        return p.SourceSha;
    }
    public string Integrate(GitPlan p)
    {
        var r = Read();
        Wire.Require(r.Topic == p.SourceSha && r.Base == p.BaseSha, "Integration conflict.");
        Save(r with { Base = p.IntegratedSha, Applied = p.IntegratedSha });
        point("integrated/" + m.Id);
        return p.IntegratedSha;
    }
    public string Rollback(GitPlan p)
    {
        var r = Read();
        Wire.Require(r.Later != "conflicting" && r.Applied == p.IntegratedSha && r.Revert == null, "Revert conflict.");
        var result = Wire.Hash(new { r.Base, r.Later, Revert = p.IntegratedSha });
        Save(r with { Base = result, Revert = result });
        point("reverted/" + m.Id);
        return result;
    }
    public bool VerifyRecovered(GitPlan p) => Read().Revert != null;
}

public static class Fixture
{
    public const string Scope = "workspace/.governance";
    public const string Key = "test-1";
    public static Target Member(string id, params string[] deps) => new(id, "repositories/" + id,
        "candidate", "remotes/" + id, "main", "merge", id, deps, [new("build","lab-ci","qualify")],
        ["windows-x64"], ["Release"], ["smoke","compatibility"]);

    public static Package Pack(Store s, Target m, string commit, string tree, string version,
        Dictionary<string,string> deps, string[] tests, string stage)
    {
        string dir = $"artifacts/{stage}/{m.Id}";
        string asset = $"{dir}/{m.Id}.bin";
        Simulator.Once(s, asset, new { m.Id, version, tree, deps });
        Simulator.Once(s, dir + "/proof.json", new { m.Id, commit, tree, tests, deps });
        return new(m.Id, version, commit, tree, [new(m.Id, commit, tree, "controlled fixture", "windows-x64",
            "Release", tests, s.Pin(dir + "/proof.json"), [s.Pin(asset)], deps)]);
    }

    public static Dictionary<string,string> Measure(Store store, Consumer c, Selection selection)
    {
        Dictionary<string,string> detected = new() { ["generation"] = selection.Generation.ToString() };
        foreach (var id in c.Products)
        {
            var p = selection.Snapshot.Packages[id];
            foreach (var build in p.Builds)
            {
                foreach (var asset in build.Artifacts) store.Check(asset);
                foreach (var (key, hash) in build.Consumed)
                    Wire.Require(selection.Snapshot.Packages[key].Digest == hash, "Mixed package generation.");
            }
            detected[id] = p.Digest;
        }
        return detected;
    }

    public static Release ReleaseFor(Target m, Package p) => new($"{m.Package}-{p.Version}", p.Version,
        $"v{p.Version}", p.Commit, p.Digest,
        p.Builds.SelectMany(b => b.Artifacts).ToDictionary(x => Path.GetFileName(x.Path), x => x.Sha256), "published");

    public static void Upload(Store s, Target m, Package p, Action<string> point)
    {
        string dest = Simulator.Product(m);
        string directory = $"{dest}/{p.Version}";
        Simulator.Once(s, directory + "/staged.json", p.Digest);
        foreach (var asset in p.Builds.SelectMany(b => b.Artifacts))
        {
            s.Check(asset);
            var path = directory + "/" + Path.GetFileName(asset.Path);
            if (!s.Exists(path)) s.PutBytes(path, File.ReadAllBytes(s.Resolve(asset.Path)));
            Wire.Require(Wire.FileHash(s.Resolve(path)) == asset.Sha256, "Duplicate version contains different bytes.");
            point("asset/" + m.Id);
        }
        var release = ReleaseFor(m, p);
        Simulator.Once(s, directory + "/release.json", release);
        s.Put(dest + "/current.json", release, true);
        point("published/" + m.Id);
    }

    public static void Seed(Store s, Policy p, Request request, Selection prior)
    {
        s.Put("policy.json", p);
        s.Put("request.json", request);
        s.Put("baseline/current.json", prior);
        s.Put("baseline/blocked.json", false);
        s.Put("baseline/prior-approval.json", prior.Snapshot.Identity);
        foreach (var m in p.Members)
        {
            var package = prior.Snapshot.Packages[m.Id];
            Upload(s,m,package,_ => {});
            s.Put($"registry/{m.Package}/prior.json", ReleaseFor(m, package));
        }
        foreach (var consumer in p.Consumers)
            s.Put($"consumers/{consumer.Id}.json", Measure(s,consumer,prior));
    }

    public static void Create(Store s, bool standalone = false)
    {
        Target[] members = standalone ? [Member("project")] : [Member("lib"), Member("engine"),
            Member("inspector","lib"), Member("editor","engine","inspector","lib")];
        var consumers = members.Select(m => new Consumer(m.Id, [m.Id, .. m.DependsOn])).ToList();
        if (!standalone) consumers.Add(new Consumer("sdk", ["engine"]));
        s.Put("recipes/input.json", new { build = "fixture-v1" });
        var p = new Policy("deployment/1", standalone ? "project" : "pixie", standalone ? "project" : "workspace",
            1, members, consumers.ToArray(), [new("recipes/input.json",s.Pin("recipes/input.json").Sha256)],
            2, 900, Admission.RequiredEffects, members.Select(m => m.Id).ToArray());
        Dictionary<string, Package> original = [];
        List<Source> candidates = [];
        foreach (var m in Admission.Order(p))
        {
            string head = Wire.Hash("head/" + m.Id), origin = Wire.Hash("base/" + m.Id);
            s.Put($"git/{m.Id}.json", new Remote(origin, head));
            original[m.Id] = Pack(s, m, origin, Wire.Hash(origin), "1.0",
                m.DependsOn.ToDictionary(x => x, x => original[x].Digest), m.Tests, "stable");
            candidates.Add(new(m.Id, head, origin, "2.0", "deploy/test"));
        }
        var prior = new Selection(41, new Snapshot(p.Scope, Wire.Hash(p), original));
        Seed(s, p, new("test", 1, Wire.Hash(p), 41, prior.Snapshot.Identity, candidates.ToArray()), prior);
        s.Put("verifier/reference.json", prior);
    }
}
