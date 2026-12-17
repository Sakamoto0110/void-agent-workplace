using System.Diagnostics;
using System.IO.Compression;
using System.Text.Json;
using System.Text.RegularExpressions;
using Vaw.Deployment;

namespace Campaign;

public sealed class Physical : IQualification
{
    static readonly Store Lab = new(@"V:\");
    readonly Store files;
    readonly bool solo;
    readonly string session;
    readonly string qualification;
    readonly JsonElement manifest;
    readonly Policy policy;
    readonly Request request;
    readonly Dictionary<string,IRepository> repositories = [];
    readonly Dictionary<string, string> names = [];
    readonly Action<string> point;
    readonly string governance = "workspace/.governance";
    static string Text(JsonElement obj,string name) => obj.GetProperty(name).GetString()!;
    public static string Command(string cwd, string exe, params string[] args)
    {
        var info = new ProcessStartInfo(exe) {
            UseShellExecute=false, WorkingDirectory=cwd, RedirectStandardOutput=true, RedirectStandardError=true,
            CreateNoWindow=true
        };
        foreach(var a in args) info.ArgumentList.Add(a);
        using var child = Process.Start(info)!;
        var output=child.StandardOutput.ReadToEndAsync();
        var err=child.StandardError.ReadToEndAsync();
        if (!child.WaitForExit(600000))
        {
            child.Kill(true);
            throw new TimeoutException(exe);
        }
        if(child.ExitCode!=0) throw new InvalidOperationException($"{exe} failed {child.ExitCode}. {output.Result} {err.Result}");
        return output.Result.Trim();
    }
    static string Git(string repo,params string[] args) => Command(repo,"git.exe",args);
    JsonElement Product(string label,string id,JsonElement? proof=null) =>
        (proof??manifest).GetProperty("generations").GetProperty(label).GetProperty("projects")
            .EnumerateArray().Single(p=>Text(p,"id")==names[id]);

    public Physical(string session,bool solo,string stop)
    {
        Wire.Require(Regex.IsMatch(session,@"\A[a-z][a-z0-9-]{0,30}\z"),"Invalid run name.");
        this.session=session;
        this.solo=solo;
        string project = solo ? "StandaloneProject" : "PixieEngineWorkspace";
        var location=Lab.Resolve(project+"/.governance/state/rehearsal/"+session);
        Directory.CreateDirectory(location);
        files = new Store(location);
        point = label =>
        {
            if (label == stop)
            {
                files.Put("interruptions/"+Wire.Hash(label)+".json",new {label,at=DateTimeOffset.UtcNow});
                Process.GetCurrentProcess().Kill();
                Thread.Sleep(Timeout.Infinite);
            }
            if (stop == "fail-"+label) throw new InvalidOperationException("Injected boundary stop "+label);
        };
        qualification=solo ? "Recovery/standalone-build/qualification.json" : "Evidence/inside/pixie/q01/qualification.json";
        manifest=Lab.Read<JsonElement>(qualification);
        Wire.Require(manifest.GetProperty("schemaVersion").GetInt32()==1,"Unknown manifest.");
        var members=solo ? new[]{Fixture.Member("project")} : new[]{Fixture.Member("engine"),Fixture.Member("lib"),
            Fixture.Member("inspector","lib"),Fixture.Member("editor","engine","inspector","lib")};
        var consumers=members.Select(m=>new Consumer(m.Id,[m.Id,..m.DependsOn])).ToList();
        if(!solo) consumers.Add(new Consumer("sdk",["engine"]));
        var entries = new List<Source>();
        var targets = new List<Target>();
        foreach (var m in members)
        {
            var name=solo?"StandaloneProject":"Pixie"+char.ToUpperInvariant(m.Id[0])+m.Id[1..];
            names[m.Id]=name;
            var repo=solo?name:project+"/"+name;
            string remote="GitRemotes/"+name+".git";
            var target=m with { Repository=repo, Remote=remote, SourceBranch=m.Id=="engine"?"main":"candidate/qualified",
                BaseBranch="base/"+session, Tests=solo?["self-test"]:["release","consumption"] };
            targets.Add(target);
            var src=Lab.Resolve(repo);
            var dest=Lab.Resolve(remote);
            var provider = new LocalRepository(new GitDelivery(Lab.Root,src,dest));
            repositories.Add(m.Id, provider);
            var tip=provider.ResolveSource(target.SourceBranch);
            var b=Product("B",m.Id);
            var a=Product("A",m.Id);
            Wire.Require(Text(b,"commit")==tip && Git(src,"rev-parse",tip+"^{tree}")==Text(b,"tree") &&
                Git(src,"rev-parse",Text(a,"commit")+"^{tree}")==Text(a,"tree"),"Wrong Git tree for "+m.Id);
            var original=Git(dest,"rev-parse","refs/heads/main");
            if(!files.Exists("request.json"))
            {
                string branch="refs/heads/"+target.BaseBranch;
                if(Git(dest,"for-each-ref","--format=%(objectname)",branch)=="")
                    Git(dest,"update-ref",branch,original,new string('0',original.Length));
                Wire.Require(Git(dest,"rev-parse",branch)==original,"Base fixture already changed.");
            }
            entries.Add(new(m.Id,tip,original,"2.0.0","candidate/"+session));
        }
        var recipes = new List<Recipe>();
        var sources = new List<string>{qualification,"BuildInputs/Baseline/Native.ps1","BuildInputs/Baseline/Inspect.ps1"};
        if (!solo) sources.AddRange(["BuildInputs/PixieRecipe/qualify.py","BuildInputs/PixieRecipe/Probe.cs"]);
        foreach (var path in sources)
        {
            var relative="recipes/"+Path.GetFileName(path);
            if(!files.Exists(relative)) files.PutBytes(relative,File.ReadAllBytes(Lab.Resolve(path)));
            Wire.Require(files.Pin(relative).Sha256==Lab.Pin(path).Sha256,"Unpinned recipe.");
            recipes.Add(new(relative,files.Pin(relative).Sha256));
        }
        policy = new("deployment/1",solo?"project":"pixie-deployment-lab",solo?"project":"workspace",1,
            targets.ToArray(),consumers.ToArray(),recipes.ToArray(),2,1800,Admission.RequiredEffects,members.Select(m=>m.Id).ToArray());
        if(!files.Exists("request.json"))
        {
            Dictionary<string,Package> old=[];
            foreach(var m in Admission.Order(policy))
            {
                var a=Product("A",m.Id);
                old[m.Id]=PackageFor(m,"A",Text(a,"commit"),Text(a,"tree"),old,"stable");
            }
            var prior=new Selection(1,new Snapshot(policy.Scope,Wire.Hash(policy),old));
            request=new(session,1,Wire.Hash(policy),1,prior.Snapshot.Identity,entries.ToArray());
            Fixture.Seed(files,policy,request,prior);
            files.Put("verifier/reference.json",prior);
        }
        else
        {
            request=files.Read<Request>("request.json");
            Wire.Require(Wire.Hash(request.Sources)==Wire.Hash(entries) && request.PolicyHash==Wire.Hash(policy),"Inputs changed.");
        }
        if (!files.Exists("native/initialized.json"))
        {
            var stable=files.Read<Selection>("verifier/reference.json");
            Activate(stable);
            foreach(var c in policy.Consumers) Adopt(c,stable);
            Verify(stable);
            files.Put("native/initialized.json",stable.Snapshot.Identity);
        }
    }
    static IEnumerable<FilePin> Pins(JsonElement product,string key)
    {
        foreach (var item in product.GetProperty(key).EnumerateArray())
        {
            var pin=new FilePin(Text(item,"path").Replace('\\','/'),Text(item,"sha256").ToLowerInvariant(),item.GetProperty("size").GetInt64());
            Lab.Check(pin);
            yield return pin;
        }
    }
    Package PackageFor(Target m,string label,string commit,string tree,IReadOnlyDictionary<string,Package> dependencies,string phase)
    {
        bool rebuild=phase=="integrated" && !solo && session=="full01";
        var source=rebuild?"Evidence/inside/pixie/i01/qualification.json":qualification;
        if(rebuild && !Lab.Exists(source)) throw new RetryLater("Awaiting independent integrated build.");
        var proof=rebuild?Lab.Read<JsonElement>(source):manifest;
        var product=Product(label,m.Id,proof);
        if(rebuild) Wire.Require(Text(product,"commit")==commit,"Rebuild was not performed on the integration commit.");
        var pins=Pins(product,"artifacts").OrderBy(f=>f.Path,StringComparer.Ordinal).ToArray();
        var tests=Pins(product,"tests").ToArray();
        var consumed=Pins(product,"consumed").ToArray();
        Wire.Require(pins.Length>0 && tests.Length>0 && Text(product,"tree")==tree,"Missing physical build proof for "+m.Id);
        var expected=m.DependsOn.Select(x=>names[x]);
        Wire.Require(Wire.Same(expected,product.GetProperty("requires").EnumerateArray().Select(x=>x.GetString()!)),"Build graph drift.");
        var consumedHashes=consumed.Select(f=>f.Sha256).ToHashSet();
        var providers=m.DependsOn.Select(d=>Pins(Product(label,d,proof),"artifacts").Select(p=>p.Sha256).ToArray()).ToArray();
        Wire.Require(providers.All(parent=>parent.Any(consumedHashes.Contains)) &&
            consumedHashes.IsSubsetOf(providers.SelectMany(x=>x)),"Undeclared or stale consumed asset.");
        var slot=rebuild?"integrated":label.ToLowerInvariant();
        var dir=$"slots/{slot}/{m.Id}";
        var package=dir+"/"+m.Id+".zip";
        var dest=files.Resolve(package);
        Directory.CreateDirectory(Path.GetDirectoryName(dest)!);
        if(!File.Exists(dest))
        {
            var temp=dest+"."+Guid.NewGuid().ToString("N")+".pending";
            using(var zip=ZipFile.Open(temp,ZipArchiveMode.Create))
                foreach(var pin in pins)
                {
                    var entry=zip.CreateEntry(pin.Path,CompressionLevel.NoCompression);
                    entry.LastWriteTime=new DateTimeOffset(2000,1,1,0,0,0,TimeSpan.Zero);
                    using var target=entry.Open();
                    using var input=File.OpenRead(Lab.Resolve(pin.Path));
                    input.CopyTo(target);
                }
            File.Move(temp,dest);
        }
        using(var zip=ZipFile.OpenRead(dest))
        {
            Wire.Require(zip.Entries.Count==pins.Length,"Unexpected package content.");
            foreach(var f in pins)
            {
                using var stream=zip.GetEntry(f.Path)!.Open();
                Wire.Require(Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(stream))==f.Sha256,"Package entry drift.");
            }
        }
        var receipt=$"proofs/{phase}/{m.Id}.json";
        var deps=m.DependsOn.ToDictionary(d=>d,d=>dependencies[d].Digest);
        Simulator.Once(files,receipt,new {label,commit,tree,source=Text(product,"commit"),manifest=Lab.Pin(source),pins,tests,consumed,deps});
        return new(m.Id,label=="A"?"1.0.0":"2.0.0",commit,tree,
            [new(m.Id,commit,tree,"Windows x64 isolated toolchain","windows-x64","Release",m.Tests,files.Pin(receipt),[files.Pin(package)],deps,
                solo?null:proof.GetProperty("generations").GetProperty(label).GetProperty("sdk").GetRawText())]);
    }
    public Package Build(Target m,GitPlan plan,bool integrated,IReadOnlyDictionary<string,Package> dependencies)
    {
        var commit=integrated?plan.IntegratedSha:plan.SourceSha;
        var tree=Git(Lab.Resolve(integrated?m.Remote:m.Repository),"rev-parse",commit+"^{tree}");
        Wire.Require(plan.TreeSha==tree && tree==Text(Product("B",m.Id),"tree"),"Unqualified tree.");
        return PackageFor(m,"B",commit,tree,dependencies,integrated?"integrated":"candidate");
    }
    string Label(Selection selected) => selected.Snapshot.Identity==request.PreviousSnapshot?"a":"b";
    void Native(string action,Selection selection)
    {
        var result=Command(files.Root,@"V:\BuildInputs\pwsh\pwsh.exe","-NoProfile","-NonInteractive","-File",
            @"V:\BuildInputs\Baseline\Native.ps1",action,files.Root,selection.Generation.ToString());
        Console.WriteLine(result);
    }
    public void Activate(Selection selected)
    {
        var label=Label(selected);
        Simulator.Once(files,$"native/request-{selected.Generation}.json",new {label,selected.Snapshot.Identity,
            products=selected.Snapshot.Packages.Values.Select(p=>new {p.Id,p.Commit,p.Digest}).ToArray()});
        Simulator.Once(files,$"native/pending-{selected.Generation}.json",selected);
        Native("activate",selected);
        point("native-selected-"+selected.Generation);
    }
    public Selection Observe(Selection recorded)
    {
        var actual=files.Read<JsonElement>("native/store/current.json").GetProperty("payload");
        long generation=actual.GetProperty("generation").GetInt64();
        var active=files.Read<Selection>($"native/pending-{generation}.json");
        var link=files.Read<JsonElement>($"native/link-{Label(active)}.json");
        Wire.Require(Text(link,"identity")==active.Snapshot.Identity && Text(link,"snapshotId")==Text(actual,"snapshotId")
            && generation>=recorded.Generation && generation<=recorded.Generation+1,"Native selection is not attributable.");
        return active;
    }
    object Slot(Consumer c,Selection selection) => new {selection.Generation,selection.Snapshot.Identity,
        artifacts=c.Products.Select(id=>{
            var f=selection.Snapshot.Packages[id].Builds.Single().Artifacts.Single();
            files.Check(f);
            return new {id,root=Path.GetDirectoryName(files.Resolve(f.Path)),name=Path.GetFileName(f.Path),f.Sha256};
        }).ToArray()};
    static string Client(Consumer c) => $"native/clients/{c.Id}/output/effective.json";
    public void Adopt(Consumer c,Selection selection) => files.Put(Client(c),Slot(c,selection),true);
    public bool Using(Consumer c,Selection selection) =>
        files.Exists(Client(c)) && Wire.Hash(files.Read<JsonElement>(Client(c)))==Wire.Hash(Slot(c,selection));
    public void Verify(Selection selection)
    {
        Wire.Require(policy.Consumers.All(c=>Using(c,selection)) && Wire.Hash(Observe(selection))==Wire.Hash(selection),
            "Physical selection or consumer drift.");
        Native("verify",selection);
        if(!solo)
        {
            var physical=Directory.GetParent(Environment.GetEnvironmentVariable("USERPROFILE")!)!.Parent!.FullName;
            var recipe=Path.Combine(physical,"BuildInputs","PixieRecipe");
            var generation=Label(selection).ToUpperInvariant();
            var id=session=="full01" && generation=="B"?"i01":"q01";
            var stdout=Command(recipe,Path.Combine(physical,"BuildInputs","python","python.exe"),"-I","-B","-u",
                Path.Combine(recipe,"qualify.py"),physical,id,"Probe"+generation,"4");
            var observed=JsonSerializer.Deserialize<JsonElement>(stdout.Split('\n').Single(l=>l.StartsWith("PROBE "))[6..]);
            Wire.Require(Text(observed,"generation")==generation,"Wrong runtime bindings.");
            var pinned=JsonSerializer.Deserialize<JsonElement>(selection.Snapshot.Packages["engine"].Builds.Single().Abi!);
            Wire.Require(Wire.Hash(observed.GetProperty("sdk"))==Wire.Hash(pinned),"Wrong loaded SDK.");
            files.Put($"probes/{Guid.NewGuid():N}.json",new {selection.Generation,observed});
        }
        if (solo)
        {
            var pack=selection.Snapshot.Packages["project"].Builds.Single().Artifacts.Single();
            var path=files.Resolve($"probes/{Guid.NewGuid():N}");
            ZipFile.ExtractToDirectory(files.Resolve(pack.Path),path);
            var dll=Directory.GetFiles(path,"StandaloneProject.dll",SearchOption.AllDirectories).Single();
            var output=Command(path,@"V:\BuildInputs\dotnet\dotnet.exe",dll,"--self-test");
            Wire.Require(output.Contains("smoke passed"),"Actual consumer probe failed.");
            files.Put($"probes/{Path.GetFileName(path)}.json",new {output,selection.Generation,pack.Sha256});
        }
    }
    public void Run(string action)
    {
        var provider=new Simulator(files,policy,request,"",point,repositories,this);
        var controller=new Coordinator(files,governance,provider,point);
        var state=controller.Execute(policy,request,action);
        var current=provider.Selected();
        var result=new {state.Status,state.Error,state.Phase,state.Intent,current.Generation,current.Snapshot.Identity,
            closed=provider.BarrierClosed(),at=DateTimeOffset.UtcNow};
        files.Put($"observations/{action}-{Guid.NewGuid():N}.json",result);
        Console.WriteLine(JsonSerializer.Serialize(result));
        if (state.Status=="INTERRUPTED" && state.Error=="Awaiting independent integrated build.") return;
        if (state.Status is not ("COMPLETED" or "ROLLED_BACK")) throw new InvalidOperationException(state.Error);
        var stable=state.Status=="ROLLED_BACK";
        Wire.Require(stable==(current.Snapshot.Identity==request.PreviousSnapshot) && !provider.BarrierClosed(),"Wrong generation.");
        foreach(var m in policy.Members)
        {
            var plan=state.Plans[m.Id];
            var dest=Lab.Resolve(m.Remote);
            var actual=Git(dest,"rev-parse",m.BaseBranch+"^{tree}");
            var expected=stable ? Git(dest,"rev-parse",plan.BaseSha+"^{tree}") : plan.TreeSha;
            Wire.Require(actual==expected,"Incorrect destination tree for "+m.Id);
            var item=current.Snapshot.Packages[m.Id];
            var release=provider.CurrentRelease(m)!;
            Wire.Require(release.Digest==item.Digest && release.Target==item.Commit &&
                provider.FindRelease(m,release.Version)?.Visibility=="published","Unverified release.");
            if(stable && provider.FindRelease(m,"2.0.0") is Release candidate)
                Wire.Require(candidate.Visibility=="withdrawn","Visible candidate after compensation.");
        }
        Verify(current);
    }
}
