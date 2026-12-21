using Vaw.Deployment;
using System.Text;

namespace Campaign;

// This endpoint belongs only to the AppContainer test executable. Neither the
// caller nor the view can provide a directory, an executable or an authority.
public static class Admin
{
    public static int Run(string[] args)
    {
        Wire.Require(args.Length == 5 && System.Text.RegularExpressions.Regex.IsMatch(
            args[2], @"\Alab-admin-[a-z0-9][a-z0-9-]{0,53}\z") && args[3] is "test-1" or "-",
            "Unknown test registration.");
        var verb = args[1];
        var s = new Store($@"V:\Recovery\campaigns\{args[2]}\B06");
        var policy = s.Read<Policy>("policy.json");
        var request = s.Read<Request>("request.json");
        var journal = new Journal(s,Fixture.Scope,request.Key);
        var state = journal.Latest ?? throw new InvalidDataException("Missing history.");
        Admission.Validate(policy,request,s);
        Wire.Require(Wire.Hash(policy)==Wire.Hash(state.Policy) && Wire.Hash(request)==Wire.Hash(state.Request),
            "Invalid test binding.");
        bool Can(string v) => v switch
        {
            "retry" => !state.Recovering && state.Status == "CI_FAILED" && state.Retries < policy.MaxRetries,
            "resume" => !state.Terminal && state.Status != "CI_FAILED",
            "abort" => !state.Terminal && state.Intent == null && !state.Recovering &&
                state.Receipts.Keys.All(k => !k.StartsWith("push/") && !k.StartsWith("merge/") && !k.StartsWith("publish/")),
            "rollback" => !state.Terminal || state.Status == "COMPLETED",
            _ => false
        };
        if (verb != "view")
        {
            Wire.Require(Can(verb) && args[3] == request.Key && args[4] == journal.Previous,"Stale or disabled control.");
            var provider = new Simulator(s,policy,request,"",_=>{});
            new Coordinator(s,Fixture.Scope,provider).Execute(policy,request,verb,args[4]);
            journal = new Journal(s,Fixture.Scope,request.Key);
            state = journal.Latest!;
        }
        var events=Enumerable.Range(1,journal.Sequence).Select(n =>
        {
            var t=s.Read<Transition>($"{Fixture.Scope}/state/deployments/{request.Key}/events/{n:D8}.json");
            return new {t.Sequence,t.At,t.Event,t.Data.Status,t.Data.Phase};
        }).ToArray();
        bool verified=false;
        try
        {
            Matrix.Verify(s,state.Status != "COMPLETED");
            verified=true;
        }
        catch (Exception) { /* Preserve access to failed evidence. */ }
        var actions = new[]{"retry","resume","abort","rollback"}.ToDictionary(k=>k,
            k=>new { enabled=Can(k), reason=Can(k)?"":"Control unavailable in "+state.Status+" with current effects." });
        var preview=Admission.Order(policy).Reverse().Select(m=>new { project=m.Id,action="Restore verified release",
            from=s.Read<Release>(Simulator.Product(m)+"/current.json").Target,to=state.PreviousReleases[m.Id]!.Target });
        Console.WriteLine(Encoding.UTF8.GetString(Wire.Bytes(new {
            status="deployment-view",scope=policy.Scope,held=false,reason="Synthetic test destinations only",
            attempts=new[]{new {request.Key,state.Status,state.Phase,events.Last().At}},
            request.Key,state,events,digest=journal.Previous,actions,preview,verified
        })));
        return 0;
    }
}
