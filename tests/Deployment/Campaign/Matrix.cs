using Vaw.Deployment;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace Campaign;

public static class Matrix
{
    public static State Step(Store s, string fault = "", string command = "run", string kill = "")
    {
        var p = s.Read<Policy>("policy.json");
        var r = s.Read<Request>("request.json");
        bool armed = true;
        void Point(string label)
        {
            if (!armed) return;
            if (kill != "" && fault == "E04" && label == "before-record/intent/push/engine")
            {
                var folder=s.Resolve(Fixture.Scope+"/state/deployments/test-1/events");
                using(var f=new FileStream(Path.Combine(folder,"00000009.json.partial.pending"),FileMode.CreateNew,FileAccess.Write))
                { f.Write("{\"sequence\":"u8);f.Flush(true); }
                label="write-interrupted";
            }
            if (kill != "" && kill == label)
            {
                s.Put("interrupted/" + Wire.Hash(kill) + ".json", label);
                Process.GetCurrentProcess().Kill();
                Thread.Sleep(Timeout.Infinite);
            }
            if (fault == "A03" && label == "before/publish/engine")
                s.Put("artifacts/test-1/integrated/engine/engine.bin", "altered", true);
            if (fault == "A10" && label == "before/merge/engine")
                File.Delete(s.Resolve("artifacts/test-1/candidate/engine/proof.json"));
            if (fault == "D09" && label == "before/merge/engine")
                s.Put("policy.json", p with { Members = p.Members.Skip(1).ToArray() }, true);
            if (fault == "G10" && label == "before/recover/git/editor")
                s.Put("policy.json", p with { Revision = p.Revision + 1 }, true);
            if (fault == "E09" && label == "before-record/intent/push/engine")
                throw new IOException("Injected storage quota exhausted.", unchecked((int)0x80070070));
            if (fault == "G03" && label == "before/push/engine")
                s.Put("Recovery/deployment/owner.json", "another owner", true);
            if (fault == "H04" && label == "before/promote/select")
                s.Put("host/revoked.json",true);
            if (fault == "H05" && label == "before/merge/engine")
                s.Put("recipes/input.json",new { build="changed" },true);
            if (fault.StartsWith("J") && int.TryParse(fault[1..],out int index))
            {
                var gates=Admission.Order(p).Select(m=>"after/merge/"+m.Id)
                    .Concat(Admission.Order(p).Select(m=>"published/"+m.Id))
                    .Concat(p.Consumers.Select(c=>"adopted/"+c.Id)).ToArray();
                if (gates[index-1]==label) throw new InvalidOperationException("Injected boundary failure "+label);
            }
            if (fault == "C01" && label == "before/push/engine" ||
                fault == "C02" && label == "pushed/engine" ||
                fault == "C03" && label == "pr-opened/engine" ||
                fault == "C04" && label == "integrated/engine" ||
                fault == "C06" && label == "asset/engine" ||
                fault == "F09" && label == "reverted/editor")
                throw new RetryLater("Injected interrupted reply " + label);
            if (fault == "D01" && label == "before/merge/lib" || fault == "D02" && label == "before/merge/editor")
                throw new InvalidOperationException("Injected merge refusal.");
            if (fault == "D07" && label == "before/merge/lib")
            {
                var git = s.Read<Remote>("git/lib.json");
                s.Put("git/lib.json", git with { Base = Wire.Hash("unrelated"), Later = "unrelated" }, true);
            }
        }
        IEffects effects = new Simulator(s,p,r,fault,Point);
        return new Coordinator(s,Fixture.Scope,effects,Point).Execute(p,r,command);
    }

    public static void Check(bool ok, string message)
    {
        if (!ok) throw new Exception("Verifier rejected " + message);
    }
    static void ExpectRefusal(Action action, string expected)
    {
        try { action(); }
        catch (Exception e) when (e is InvalidDataException or InvalidOperationException or IOException or UnauthorizedAccessException)
        {
            Check(e.Message.Contains(expected, StringComparison.OrdinalIgnoreCase), $"{expected} ({e.Message})");
            return;
        }
        throw new Exception("Expected refusal " + expected);
    }

    // Derive compatibility from the bytes in the independent registry and the fixture
    // package metadata. A journal status alone is never evidence of successful recovery.
    public static void Verify(Store s, bool stable)
    {
        var prior = s.Read<Selection>("verifier/reference.json");
        var current = s.Read<Selection>("baseline/current.json");
        var policy = s.Read<Policy>("policy.json");
        Check(!s.Read<bool>("baseline/blocked.json"), "blocked barrier");
        Check(stable ? prior.Snapshot.Identity == current.Snapshot.Identity && current.Generation is 41 or 43 :
            current.Generation == 42 && prior.Snapshot.Identity != current.Snapshot.Identity, "active selection");
        foreach (var m in policy.Members)
        {
            var package = current.Snapshot.Packages[m.Id];
            var remote = s.Read<Remote>($"git/{m.Id}.json");
            Check(stable ? remote.Applied == null || remote.Revert != null :
                remote.Base == package.Commit && remote.Applied == remote.Base && remote.Revert == null, "git result " + m.Id);
            var release = s.Read<Release>($"registry/{m.Package}/current.json");
            Check(release.Target == package.Commit && release.Version == (stable ? "1.0" : "2.0"), "published version");
            var asset = s.Resolve($"registry/{m.Package}/{release.Version}/{m.Id}.bin");
            var digest = Wire.FileHash(asset);
            Check(digest == package.Builds.Single().Artifacts.Single().Sha256 &&
                digest == release.Assets[m.Id + ".bin"], "artifact bytes");
            using var body = System.Text.Json.JsonDocument.Parse(File.ReadAllBytes(asset));
            var meta = body.RootElement;
            Check(meta.GetProperty("tree").GetString() == package.Tree, "release tree");
            foreach (var dependency in m.DependsOn)
                Check(meta.GetProperty("deps").GetProperty(dependency).GetString() ==
                    current.Snapshot.Packages[dependency].Digest, "mixed set");
            var changed = $"registry/{m.Package}/2.0/release.json";
            if (stable && s.Exists(changed))
                Check(s.Read<Release>(changed).Visibility == "withdrawn", "still published");
        }
        foreach (var c in policy.Consumers)
        {
            var observed = s.Read<Dictionary<string,string>>($"consumers/{c.Id}.json");
            Check(observed["generation"] == current.Generation.ToString(), "stale consumer " + c.Id);
            foreach (string product in c.Products)
                Check(observed[product] == current.Snapshot.Packages[product].Digest, "consumer drift");
        }
    }

    static void Status(State state, params string[] accepted) =>
        Check(accepted.Contains(state.Status), $"unexpected {state.Status} at {state.Phase}: {state.Error}");

    static void Restore(Store s)
    {
        var state = Step(s,"","rollback");
        Status(state,"ROLLED_BACK");
        Verify(s,true);
        var observed = Wire.Hash(state);
        Check(Wire.Hash(Step(s,"","rollback")) == observed, "second rollback changed the attempt");
        Verify(s,true);
    }

    static void Complete(Store s, string action = "run")
    {
        Status(Step(s,"",action),"COMPLETED");
        Verify(s,false);
    }

    public static void Run(Store s, string id, string[] args)
    {
        var stage = args.FirstOrDefault() ?? "start";
        if (stage is "start" or "crash" or "suspend") Fixture.Create(s,id=="single");
        var p = s.Read<Policy>("policy.json");
        var request = s.Read<Request>("request.json");
        var prior = s.Read<Selection>("verifier/reference.json");
        var engine = p.Members.SingleOrDefault(m => m.Id == "engine");
        var submitted = request.Sources[0];
        void Red(string expected)
        {
            var st = Step(s,id);
            Status(st,"RECOVERY_REQUIRED","BLOCKED");
            Check(st.Error!.Contains(expected,StringComparison.OrdinalIgnoreCase), st.Error);
        }

        switch(id)
        {
            case "K01": case "K02": case "K03": case "K04": case "K05": case "K06":
                CiWaitScenarios.Run(s, id, p, request); break;
            case "single": case "green":
                Complete(s); Restore(s); break;
            case "A01": case "A02":
                var initial = s.Read<Remote>("git/lib.json");
                s.Put("git/lib.json",id=="A01" ? initial with { Source = Wire.Hash("other") }
                    : initial with { Base = Wire.Hash("other") },true);
                Red(id=="A01" ? "Selected branch" : "base"); break;
            case "A03": Red("changed"); break;
            case "A04": case "D08":
                Fixture.Upload(s,engine!,prior.Snapshot.Packages["engine"] with { Version="2.0" }, _ => {});
                s.Put("registry/engine/current.json",s.Read<Release>("registry/engine/1.0/release.json"),true);
                Red("collision"); break;
            case "A05": case "D05": case "D10": Red("Incompatible dependency"); break;
            case "A06": Red("snapshot"); Restore(s); break;
            case "A07": case "D06": Red("Adoption"); Restore(s); break;
            case "A08":
                s.Put("recipes/input.json",new { build="unknown" },true);
                ExpectRefusal(()=>Step(s),"Recipe has changed"); break;
            case "A09": Red("Approval"); Restore(s); break;
            case "A10": Red("proof.json"); break;
            case "B01": case "B02": Red("Compiler failed"); break;
            case "B03": case "B04": Red("Build proof"); break;
            case "B05": case "B08":
                Status(Step(s,id),"CI_PENDING"); Verify(s,true); Complete(s,"resume"); break;
            case "B06": case "B09":
                if (stage=="suspend") {Status(Step(s,id),"CI_FAILED");Verify(s,true);break;}
                Status(Step(s,id),"CI_FAILED"); Verify(s,true); Complete(s,"retry");
                var saved = new Journal(s,Fixture.Scope,Fixture.Key).Latest!;
                var runs = saved.Checks;
                Check(runs["pre/inspector/0"][0].Run == runs["pre/inspector/1"][0].Run &&
                    runs["pre/inspector/1"][0].Attempt == 2, "retry identity"); break;
            case "B07": Red("Stale"); Verify(s,true); break;
            case "B10": Red("source"); Restore(s); break;
            case "C07":
                Status(Step(s,id),"CI_PENDING"); Verify(s,true); Complete(s,"resume"); break;
            case "C01": case "C02": case "C03": case "C04": case "C05": case "C06":
                Status(Step(s,id),"INTERRUPTED");
                if(id=="C01") Check(s.Read<Remote>("git/engine.json").Topic==null,"topic created early");
                if(id=="C04") Check(s.Read<Remote>("git/engine.json").Applied!=null,"missing remote merge");
                Complete(s,"resume"); break;
            case "C08": ExpectRefusal(()=>Step(s,id),"expired"); Verify(s,true); break;
            case "C09": Red("rights"); Restore(s); break;
            case "C10": Red("PR receipt"); break;
            case "D01": case "D02":
                Red("merge refusal");
                Check(p.Members.Count(m => s.Read<Remote>($"git/{m.Id}.json").Applied != null) ==
                    (id=="D01" ? 1 : 3), "partial merge count");
                Restore(s); break;
            case "D03": case "D04": Red("Publication refused"); Restore(s); break;
            case "D07":
                Red("remote state"); Restore(s);
                Check(s.Read<Remote>("git/lib.json").Later=="unrelated","lost independent edit"); break;
            case "D09": Red("authority"); break;
            case "E01": case "E02": case "E03": case "E04": case "E05": case "E06": case "E07": case "E08":
                var point = id switch
                {
                    "E01" => "before-record/intent/push/engine",
                    "E02" => "after-record/intent/push/engine",
                    "E03" => "integrated/engine",
                    "E04" => "write-interrupted",
                    "E05" => "published/lib",
                    "E06" => "selection-written",
                    "E07" => "adopted/engine",
                    _ => "reverted/editor"
                };
                if(stage == "crash")
                {
                    if(id=="E08") Complete(s);
                    Step(s,id,id=="E08" ? "rollback" : "run",point);
                    throw new Exception("Crash was not reached.");
                }
                Check(stage=="restart" && s.Exists("interrupted/"+Wire.Hash(point)+".json"),"interruption missing");
                if(id is "E01" or "E02") Check(s.Read<Remote>("git/engine.json").Topic==null,"early effect");
                if(id=="E08") Restore(s);
                else if(id is "E06" or "E07") Restore(s);
                else { Complete(s,"resume"); Restore(s); }
                break;
            case "E09":
                Red("quota");
                Check(s.Read<Remote>("git/engine.json").Topic==null,"unsafe dispatch");
                Verify(s,true); Complete(s,"resume"); break;
            case "E10":
                Complete(s);
                s.Put($"{Fixture.Scope}/state/deployments/{Fixture.Key}/events/00000001.json",
                    s.Read<Transition>($"{Fixture.Scope}/state/deployments/{Fixture.Key}/events/00000001.json") with { Event="corrupt" }, true);
                ExpectRefusal(()=>Step(s,"","rollback"),"history"); Verify(s,false); break;
            case "F01": case "F02": case "F03": case "F04": case "F05": case "F06": case "F07": case "F08": case "F09": case "F10":
                Complete(s);
                var oldFile = prior.Snapshot.Packages["engine"].Builds.Single().Artifacts.Single();
                if(id=="F01") File.Delete(s.Resolve(oldFile.Path));
                if(id=="F02") s.Put(oldFile.Path,"damaged",true);
                if(id is "F03" or "F04")
                {
                    var old = s.Read<Remote>("git/editor.json");
                    s.Put("git/editor.json",old with { Base=Wire.Hash("later"),Later=id=="F03"?"conflicting":"independent" },true);
                }
                if(id=="F04" || id=="F07")
                {
                    Restore(s);
                    if(id=="F04") Check(s.Read<Remote>("git/editor.json").Later=="independent","lost contribution");
                }
                else if(id=="F06")
                {
                    var denied=Step(s,id,"rollback");
                    Status(denied,"RECOVERY_REQUIRED");
                    Check(denied.Error!.Contains("rights withdrawn"),"recovery denial");
                    Verify(s,false);
                }
                else
                {
                    Status(Step(s,id,"rollback"),"RECOVERY_REQUIRED");
                    if(id=="F09") Restore(s);
                }
                break;
            case "G01":
                using (var lock1 = new Writer(s))
                    ExpectRefusal(()=>Step(s),"process");
                Complete(s); break;
            case "G02":
                var parked = Step(s,"B05"); Status(parked,"CI_PENDING");
                var conflicting = new State { Policy=p with { Scope="second" },Request=request with { Id="other" },
                    Prior=prior,PreviousReleases=parked.PreviousReleases };
                using (var writer = new Writer(s))
                    ExpectRefusal(()=>new Journal(s,"other/.governance","other-1").Reserve(writer,conflicting),"conflicting");
                Complete(s,"resume"); break;
            case "G03": ExpectRefusal(()=>Step(s,id),"lease");
                Check(s.Read<Remote>("git/engine.json").Topic==null,"stale owner wrote"); break;
            case "G04": case "G05":
                var sentinel="work/"+(id=="G04"?"pending":"unpublished")+".json";
                s.Put(sentinel,new { branch="private", localCommit=Wire.Hash("owned work"), tracked="user", untracked="untracked" });
                var before=s.Pin(sentinel);
                Complete(s); Restore(s); s.Check(before); break;
            case "G06":
                var unexpected=p with { AllowedEffects=[..p.AllowedEffects,"delete-branch"] };
                ExpectRefusal(()=>Admission.Order(unexpected),"effect"); Verify(s,true); break;
            case "G07":
                foreach(var forbidden in new[]{@"C:\forbidden\file","../../outside","folder/.local/file","Z:/absolute","aux"})
                    ExpectRefusal(()=>s.Resolve(forbidden),"Untrusted");
                break;
            case "G08":
                // Junction created by the host points to a non-writable synthetic sentinel.
                ExpectRefusal(()=>s.Resolve("escape/outside.txt"),"Linked"); break;
            case "G09":
                if(stage=="suspend"){Status(Step(s,"B05"),"CI_PENDING");break;}
                Check(stage=="restart" && !Directory.Exists(Path.Combine(s.Root, ".local")),"scratch still present");
                Complete(s,"resume"); Restore(s); break;
            case "G10":
                Complete(s); Status(Step(s,id,"rollback"),"RECOVERY_REQUIRED"); break;
            case "H01":
                Check(Wire.Same(Admission.Invalidated(p,"lib"),["lib","inspector","editor"]),"transitive invalidation");
                Check(Wire.Same(Admission.Invalidated(p,"engine"),["engine","editor"]),"SDK invalidation");
                ExpectRefusal(()=>Admission.Order(p with {Members=p.Members.Select(m=>m.Id=="lib"?
                    m with {DependsOn=["editor"]}:m).ToArray()}),"cycle");
                ExpectRefusal(()=>Admission.Order(p with {ParentWorkspace="another"}),"independently");
                Verify(s,true);break;
            case "H02":
                RedBuildAndCancel("abort","ABORTED");break;
            case "H03":
                RedBuildAndCancel("supersede","SUPERSEDED");
                s.Put("request.json",request with {Attempt=2,Supersedes=request.Key},true);
                Complete(s);Verify(s,false);break;
            case "H04":
                Status(Step(s,id),"CI_FAILED");
                Check(s.Read<Selection>("baseline/current.json").Generation==41,"premature selection");
                Restore(s);break;
            case "H05":
                Red("Recipe has changed");break;
            case "H06":
                Status(Step(s,"B06"),"CI_FAILED");
                Status(Step(s,"B09","retry"),"CI_FAILED");
                Status(Step(s,"B09","retry"),"CI_FAILED");
                ExpectRefusal(()=>Step(s,"","retry"),"limit");Verify(s,true);break;
            case "H07":
                Status(Step(s,"approval-missing"),"AWAITING_APPROVAL");
                Check(!s.Exists("registry/engine/2.0/release.json"),"approval bypass");
                Complete(s,"resume");Restore(s);break;
            case "H08":
                Status(Step(s,"B06"),"CI_FAILED");
                ExpectRefusal(()=>Step(s,"","abort"),"reconciled");
                Restore(s);break;
            case "H09":
                Complete(s);
                var reset=s.Read<Remote>("git/editor.json");
                s.Put("git/editor.json", reset with {Applied=null,Base=request.Sources.Single(x=>x.Id=="editor").Base},true);
                var gone=Step(s,"","rollback");
                Status(gone,"RECOVERY_REQUIRED");
                Check(gone.Error!.Contains("disappeared") && s.Read<bool>("baseline/blocked.json"),"lost integration");
                break;
            case "H10":
                Complete(s);
                Status(Step(s,"F09","rollback"),"RECOVERY_REQUIRED");
                s.Put("baseline/blocked.json",false,true);
                var changed=Step(s,"","rollback");
                Status(changed,"RECOVERY_REQUIRED");
                Check(changed.Error!.Contains("barrier") && s.Read<Remote>("git/inspector.json").Revert==null,
                    "unsafe rollback through an open barrier");
                break;
            case var boundary when boundary.StartsWith("J"):
                Red("Injected boundary failure");
                Check(s.Read<bool>("baseline/blocked.json") ||
                    s.Read<Selection>("baseline/current.json").Snapshot.Identity==prior.Snapshot.Identity,"unsafe partial use");
                Restore(s);break;
            default: throw new ArgumentException("Unknown case " + id);
        }
        void RedBuildAndCancel(string action,string outcome)
        {
            Status(Step(s,"B01"),"RECOVERY_REQUIRED");
            Status(Step(s,"",action),outcome);
            Verify(s,true);
        }
    }
}
