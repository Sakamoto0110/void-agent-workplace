using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text.Json;
using Vaw.Deployment;

namespace Campaign;

public static class Program
{
    [DllImport("advapi32.dll", SetLastError=true)]
    static extern bool GetTokenInformation(IntPtr token, int info, IntPtr data, int length, out int required);

    public static void Isolated()
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        using var identity = WindowsIdentity.GetCurrent();
        IntPtr data = Marshal.AllocHGlobal(1024);
        try
        {
            Wire.Require(GetTokenInformation(identity.Token, 29, data, 1024, out _) && Marshal.ReadInt32(data) == 1 &&
                GetTokenInformation(identity.Token, 31, data, 1024, out _), "Isolated test identity required.");
            var sid = new SecurityIdentifier(Marshal.ReadIntPtr(data));
            Wire.Require(sid.Value == File.ReadAllText(@"V:\BuildInputs\lab-sid.txt").Trim(), "Wrong lab identity.");
        }
        finally { Marshal.FreeHGlobal(data); }
    }

    public static int Main(string[] args)
    {
        try
        {
            Isolated();
            if (args.FirstOrDefault()=="admin") return Admin.Run(args);
            if (args.FirstOrDefault()=="physical")
            {
                Wire.Require(args.Length==5 && args[2] is "solo" or "pixie","Expected session, mode, action, checkpoint.");
                new Physical(args[1],args[2]=="solo",args[4]).Run(args[3]);
                return 0;
            }
            Wire.Require(args.Length >= 2 && Wire.IsId(args[0]), "Usage: Campaign <session> <case>...");
            int failures=0;
            foreach (var name in args.Skip(1))
            {
                try
                {
                var watch = System.Diagnostics.Stopwatch.StartNew();
                var pieces = name.Split('+');
                string id = pieces[0];
                Wire.Require(Wire.IsId(id.ToLowerInvariant()), "Invalid scenario.");
                var dir = $@"V:\Recovery\campaigns\{args[0]}\{id}";
                Directory.CreateDirectory(dir);
                var store = new Store(dir);
                Matrix.Run(store,id,pieces.Skip(1).ToArray());
                var result = new { test = id, stage = pieces.Last(), milliseconds = watch.ElapsedMilliseconds,
                    time = DateTimeOffset.UtcNow, passed = true };
                store.Put($"result-{pieces.Last()}.json",result);
                Console.WriteLine(JsonSerializer.Serialize(result));
                }
                catch(Exception failure)
                {
                    failures++;
                    Console.Error.WriteLine(name + " " + failure);
                }
            }
            return failures == 0 ? 0 : 1;
        }
        catch (Exception e) { Console.Error.WriteLine(e); return 1; }
    }
}
