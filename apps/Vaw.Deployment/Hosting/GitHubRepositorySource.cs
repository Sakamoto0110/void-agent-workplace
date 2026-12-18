using System.Diagnostics;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using static Vaw.Deployment.GitHubRepository;

namespace Vaw.Deployment;

internal interface IGitHubSource
{
    string Resolve(string branch);
    string[] Commits(string baseSha, string sourceSha, bool linear);
    string Tree(string sha);
    byte[] Pack(string baseSha, string sourceSha);
}

// Git runs locally, without transport, user configuration, replacement objects or
// credentials. Only committed objects reachable from the pinned input can leave.
internal sealed class LocalGitHubSource : IGitHubSource
{
    readonly string root;
    readonly string gitDir;

    public LocalGitHubSource(string absoluteCheckout)
    {
        root = new Store(absoluteCheckout).Root;
        gitDir = Path.Combine(root, ".git");
        CheckSource();
    }

    void CheckSource()
    {
        var git = new Store(gitDir);
        Wire.Require(!git.Exists("shallow") && !git.Exists("info/grafts") &&
            !git.Exists("objects/info/alternates") && !git.Exists("commondir"), "Unsupported hosted source.");
        foreach (string path in new[] { "objects", "refs", "config", "HEAD", "packed-refs" })
            git.Resolve(path);
    }

    public string Resolve(string branch) => Sha(Read("show-ref", "--verify", "--hash", "refs/heads/" + Branch(branch)));
    public string Tree(string sha) => Sha(Read("rev-parse", "--verify", Sha(sha) + "^{tree}"));

    // A push can start Actions immediately. Check the committed object database
    // before transfer, including workflows outside the required job list.
    internal void CheckWorkflows(string basis, string candidate, HostedWorkflow[] workflows)
    {
        const string directory = ".github/workflows";
        Wire.Require(Read("ls-tree", Sha(basis), "--", directory) ==
            Read("ls-tree", Sha(candidate), "--", directory),
            "Review workflow updates separately before a hosted deployment.");
        foreach (var item in workflows)
        {
            item.Validate();
            var row = Read("ls-tree", candidate, "--", item.Path);
            Wire.Require(row == $"100644 blob {item.Blob}\t{item.Path}" ||
                row == $"100755 blob {item.Blob}\t{item.Path}", "Unexpected local workflow revision.");
        }
    }

    public string[] Commits(string baseSha, string sourceSha, bool linear)
    {
        Wire.Require(Read("merge-base", Sha(baseSha), Sha(sourceSha)) == baseSha,
            "Hosted candidate must contain the pinned remote base.");
        var history = Read("rev-list", "--parents", "--reverse", "--topo-order", baseSha + ".." + sourceSha, "--");
        var commits = new List<string>();
        foreach (var row in history.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            var fields = row.Split(' ');
            if (linear)
                Wire.Require(fields.Length == 2 && fields[1] == (commits.Count == 0 ? baseSha : commits[^1]),
                    "Hosted rebase requires a linear candidate.");
            commits.Add(Sha(fields[0]));
        }
        return commits.ToArray();
    }

    public byte[] Pack(string baseSha, string sourceSha) =>
        Run(["pack-objects", "--stdout", "--revs", "--threads=2", "--quiet"],
            Sha(sourceSha) + "\n^" + Sha(baseSha) + "\n", 256 * 1024 * 1024);

    string Read(params string[] args) =>
        Encoding.ASCII.GetString(Run(args, "", 4 * 1024 * 1024)).TrimEnd('\r','\n').Replace("\r\n","\n");

    byte[] Run(string[] args, string input, int limit)
    {
        CheckSource();
        bool windows = OperatingSystem.IsWindows();
        var git = windows ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            "Git", "cmd", "git.exe") : "/usr/bin/git";
        Wire.Require(Path.IsPathFullyQualified(git) && File.Exists(git), "Trusted Git installation unavailable.");
        var start = new ProcessStartInfo(git)
        {
            WorkingDirectory = root, UseShellExecute = false, RedirectStandardInput = true,
            RedirectStandardOutput = true, RedirectStandardError = true, CreateNoWindow = true
        };
        var env = start.Environment;
        env.Clear();
        if (windows)
        {
            var system = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            env["SystemRoot"] = env["WINDIR"] = system;
            env["PATH"] = Path.GetDirectoryName(git) + ";" + Path.Combine(system, "System32");
        }
        else env["PATH"] = "/usr/bin:/bin";
        env["GIT_CONFIG_GLOBAL"] = windows ? "NUL" : "/dev/null";
        env["GIT_DIR"] = gitDir;
        env["GIT_CONFIG_NOSYSTEM"] = env["GIT_ATTR_NOSYSTEM"] = env["GIT_NO_LAZY_FETCH"] = "1";
        env["GIT_NO_REPLACE_OBJECTS"] = "1";
        env["GIT_OPTIONAL_LOCKS"] = env["GIT_TERMINAL_PROMPT"] = "0";
        env["GIT_ALLOW_PROTOCOL"] = "none";
        foreach (string option in new[] { "core.hooksPath=/dev/null", "core.fsmonitor=false", "core.longpaths=true",
            "credential.helper=", "protocol.allow=never", "gc.auto=0", "maintenance.auto=false" })
        {
            start.ArgumentList.Add("-c");
            start.ArgumentList.Add(option);
        }
        foreach (string arg in args) start.ArgumentList.Add(arg);
        using var process = Process.Start(start) ?? throw new InvalidOperationException("Unable to start Git.");
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(4));
        using var output = new MemoryStream();
        try
        {
            var token = timeout.Token;
            var drain = process.StandardError.BaseStream.CopyToAsync(Stream.Null, token);
            process.StandardInput.BaseStream.Write(Encoding.ASCII.GetBytes(input));
            process.StandardInput.Close();
            var buffer = new byte[81920];
            while (process.StandardOutput.BaseStream.ReadAsync(buffer.AsMemory(), token).AsTask().GetAwaiter().GetResult() is > 0 and var n)
            {
                Wire.Require(output.Length + n <= limit, "Hosted Git input exceeds the transfer limit.");
                output.Write(buffer, 0, n);
            }
            Task.WhenAll(drain, process.WaitForExitAsync(token)).GetAwaiter().GetResult();
            Wire.Require(process.ExitCode == 0, "Cannot read pinned Git history.");
            return output.ToArray();
        }
        catch (OperationCanceledException) { throw new TimeoutException("Local Git read timed out."); }
        finally { if (!process.HasExited) process.Kill(entireProcessTree: true); }
    }
}

// Git smart HTTP v0. Send exactly one create-only ref update with an all-zero
// expected old ID. Never accept a caller-provided update command or force flag.
internal static class GitHubPacket
{
    const string Zero = "0000000000000000000000000000000000000000";

    static IEnumerable<string?> Parse(byte[] input)
    {
        int pos = 0;
        while (pos < input.Length)
        {
            Wire.Require(input.Length - pos >= 4, "Truncated Git response.");
            var hex = Encoding.ASCII.GetString(input, pos, 4);
            // Numeric parsing alone also accepts trailing NULs, including a fake flush.
            if (!hex.All(char.IsAsciiHexDigit) ||
                !int.TryParse(hex, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out int size))
                throw new InvalidDataException("Invalid Git packet length.");
            pos += 4;
            if (size == 0) { yield return null; continue; }
            Wire.Require(size is >= 4 and <= 65520 && size - 4 <= input.Length - pos, "Invalid Git packet.");
            var line = Encoding.UTF8.GetString(input, pos, size - 4);
            yield return line.EndsWith('\n') ? line[..^1] : line;
            pos += size - 4;
        }
    }

    public static void VerifyAdvertisement(GitPlan p, byte[] advertisement, bool expectTopic)
    {
        string topic = "refs/heads/" + Branch(p.TopicBranch);
        string target = "refs/heads/" + Branch(p.BaseBranch);
        var lines = Parse(advertisement).GetEnumerator();
        using (lines)
        {
            Wire.Require(lines.MoveNext() && lines.Current == "# service=git-receive-pack" &&
                lines.MoveNext() && lines.Current == null, "Missing Git service declaration.");
            bool first = true, sawBase = false, sawTopic = false, ended = false;
            while (lines.MoveNext())
            {
                if (lines.Current is not { } line) { ended = true; break; }
                var pieces = line.Split('\0');
                Wire.Require(pieces.Length == (first ? 2 : 1), "Invalid Git advertisement.");
                if (first)
                {
                    var capabilities = pieces[1].Split(' ');
                    Wire.Require(capabilities.Contains("report-status") &&
                        capabilities.All(c => !c.StartsWith("object-format=") || c == "object-format=sha1"),
                        "Git server cannot confirm this transaction.");
                    first = false;
                }
                var fields = pieces[0].Split(' ');
                Wire.Require(fields.Length == 2, "Invalid Git ref.");
                if (fields[1].Equals(topic, StringComparison.OrdinalIgnoreCase))
                {
                    Wire.Require(expectTopic && !sawTopic && fields[1] == topic && fields[0] == Sha(p.SourceSha),
                        "Unexpected or ambiguous deployment topic.");
                    sawTopic = true;
                }
                if (!fields[1].Equals(target, StringComparison.OrdinalIgnoreCase)) continue;
                Wire.Require(!sawBase && fields[1] == target && fields[0] == Sha(p.BaseSha), "Git advertised another base.");
                sawBase = true;
            }
            Wire.Require(sawBase && sawTopic == expectTopic && ended && !lines.MoveNext(), "Incomplete Git advertisement.");
        }
    }

    public static byte[] Create(GitPlan p, byte[] advertisement, byte[] pack)
    {
        VerifyAdvertisement(p, advertisement, expectTopic: false);
        string topic = "refs/heads/" + Branch(p.TopicBranch);
        // Git SHA-1 pack checksum is a protocol integrity check, independent of the artifact digest.
        Wire.Require(pack.Length >= 32 && pack.AsSpan(0, 4).SequenceEqual("PACK"u8) &&
            SHA1.HashData(pack.AsSpan(0, pack.Length - 20)).AsSpan().SequenceEqual(pack.AsSpan(pack.Length - 20)),
            "Invalid local Git pack.");
        var lineBody = $"{Zero} {Sha(p.SourceSha)} {topic}\0report-status\n";
        var prefix = Encoding.ASCII.GetBytes($"{lineBody.Length + 4:x4}{lineBody}0000");
        var result = new byte[prefix.Length + pack.Length];
        prefix.CopyTo(result, 0);
        pack.CopyTo(result, prefix.Length);
        return result;
    }

    public static void Check(string branch, byte[] response, Func<bool>? reconcile = null)
    {
        string expected = "ok refs/heads/" + Branch(branch);
        // A successful HTTP exchange can have an incomplete report. Only a complete
        // pkt-line stream with a prefix of our one positive status is reconcilable.
        // Never discard an ng, another ref, an unknown record or a framing error.
        Wire.Require(response.Length <= 4096, "Oversized Git receive-pack report.");
        var lines = Parse(response).Take(5).ToArray();
        if (lines is ["unpack ok", var topic, null] && topic == expected) return;
        bool incomplete = lines is [null] or ["unpack ok", null];
        bool extraFlush = lines is ["unpack ok", var reported, null, null] && reported == expected;
        if ((incomplete || extraFlush) && reconcile?.Invoke() == true) return;
        throw new Uncertain($"Unconfirmed Git receive-pack report ({response.Length} bytes). Reconcile the remote ref.");
    }
}
