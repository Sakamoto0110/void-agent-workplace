using System.Diagnostics;

// Used only on the baseline regression process PATH. Unlike the PowerShell
// registration fixture, the baseline uses ProcessStartInfo directly.
if (Environment.GetEnvironmentVariable("USERNAME") != "VawLab" ||
    Environment.GetEnvironmentVariable("GIT_ALLOW_PROTOCOL") != "file" ||
    Environment.GetEnvironmentVariable("GIT_CONFIG_NOSYSTEM") != "1") return 86;
var home=Environment.GetEnvironmentVariable("USERPROFILE")!;
var root=Directory.GetParent(home)!.Parent!.FullName;
if (Path.GetFileName(root)!="VAW-Deployment-Lab" || !File.Exists(@"V:\BuildInputs\lab-sid.txt")) return 87;
var executable=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Git","cmd","git.exe");
var discover=args.Contains("--show-toplevel") && args.Contains("rev-parse");
var start=new ProcessStartInfo(executable) { UseShellExecute=false, RedirectStandardOutput=discover };
foreach (var arg in args) start.ArgumentList.Add(arg);
if (args is ["-C",string folder,"init","-q"])
{
    var gitDir=Path.Combine(Path.GetFullPath(folder),".git");
    if (!gitDir.StartsWith(@"V:\Recovery\regr",StringComparison.OrdinalIgnoreCase) ||
        !gitDir.EndsWith(@"\source-workspace\.git",StringComparison.OrdinalIgnoreCase) || Path.Exists(gitDir)) return 88;
    Directory.CreateDirectory(gitDir);
    File.WriteAllText(Path.Combine(gitDir,"HEAD"),"ref: refs/heads/main\n");
    start.ArgumentList.Add("--template=");
}
using var child=Process.Start(start)!;
if (discover)
{
    var line=child.StandardOutput.ReadToEnd();
    string prefix=root.Replace('\\','/')+"/";
    if (line.StartsWith(prefix,StringComparison.OrdinalIgnoreCase))
        line="V:/"+line[prefix.Length..];
    Console.Write(line);
}
child.WaitForExit();
return child.ExitCode;
