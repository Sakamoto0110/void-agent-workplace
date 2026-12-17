using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

public sealed record GitPlan(
    string BaseBranch, string TopicBranch, string Strategy, string OperationId,
    string BaseSha, string SourceSha, string[] Commits, string[] IntegratedCommits,
    string IntegratedSha, string TreeSha)
{
    public string ObjectFormat => BaseSha.Length == 64 ? "sha256" : "sha1";
    public string[][] IntegratedParents => IntegratedCommits.Select((_, index) =>
        Strategy == "merge" ? new[] { BaseSha, SourceSha } :
        new[] { index == 0 ? BaseSha : IntegratedCommits[index - 1] }).ToArray();
}

public sealed record GitObservation(
    string BaseTip, string? TopicTip, bool Pushed, bool Integrated, bool Reverted, string? RevertSha);

// Local hosting provider for the isolated laboratory. The coordinator supplies an admitted
// laboratory root, durable intent and ownership fencing. No product checkout is edited.
public sealed class GitDelivery
{
    private readonly string root, source, destination, stage, scratch;
    private readonly Dictionary<string, string> configs = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> prepared = [];
    private static readonly StringComparison Paths = OperatingSystem.IsWindows()
        ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;

    public GitDelivery(string labRoot, string repository, string remote)
    {
        root = Absolute(labRoot);
        Check(Directory.Exists(root) && (Path.GetPathRoot(root) != root ||
              root.Equals(@"V:\", StringComparison.OrdinalIgnoreCase)), "Invalid lab root.");
        CheckPath(root);
        source = Child(repository);
        destination = Child(remote);
        Check(!Inside(source, destination) && !Inside(destination, source), "Overlapping Git roots.");
        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(source + "\n" + destination)));
        stage = Child(Path.Combine(root, "Recovery", "git", key + ".git"));
        scratch = Child(Path.Combine(root, ".local", "git-provider"));
        foreach (var work in new[] { stage, scratch })
            foreach (var repo in new[] { source, destination })
                Check(!Inside(repo, work) && !Inside(work, repo), "Git storage overlaps a repository.");
        Validate();
    }

    public string ResolveSource(string branch)
    {
        Validate();
        return Head(source, branch);
    }

    public GitPlan Prepare(string baseBranch, string topicBranch, string sourceSha, string strategy, string operationId)
    {
        Validate();
        Branch(baseBranch);
        Branch(topicBranch);
        ObjectId(sourceSha);
        Check(strategy is "merge" or "squash" or "rebase", "Unsupported integration strategy.");
        Check(Regex.IsMatch(operationId, @"\A[a-zA-Z0-9./:_-]{1,200}\z"), "Invalid operation ID.");
        var baseSha = Head(destination, baseBranch);
        Check(baseSha.Length == sourceSha.Length, "Git object formats differ.");
        Check(Git(source, "cat-file", "-t", sourceSha) == "commit", "Source commit missing from local clone.");
        Check(HeadOrNull(destination, topicBranch) is not { } topic || topic == sourceSha,
            "Deployment topic already points to another commit.");
        Check(baseSha == sourceSha || !baseBranch.Equals(topicBranch, StringComparison.OrdinalIgnoreCase),
            "Delivery requires a separate topic.");
        var plan = Build(baseBranch, topicBranch, sourceSha, strategy, operationId, baseSha, source);
        Remember(plan);
        return plan;
    }

    public string Push(GitPlan plan)
    {
        var state = Observe(plan);
        Check(!state.Reverted, "This deployment has been compensated.");
        if (state.Pushed) return plan.SourceSha;
        Check(state.BaseTip == plan.BaseSha && state.TopicTip == null, "Remote refs moved before topic delivery.");
        Transfer(plan.SourceSha, plan.BaseSha);
        CompareExchange(plan.TopicBranch, plan.SourceSha, new string('0', plan.SourceSha.Length),
            plan.BaseBranch, plan.BaseSha);
        Check(Head(destination, plan.TopicBranch) == plan.SourceSha, "Topic push could not be confirmed.");
        return plan.SourceSha;
    }

    public string Integrate(GitPlan plan)
    {
        var state = Observe(plan);
        Check(state.Pushed && !state.Reverted, "No confirmed topic or delivery already compensated.");
        if (state.BaseTip == plan.IntegratedSha) return state.BaseTip;
        Check(state.BaseTip == plan.BaseSha, "Remote base changed. Requalify before integration.");
        Transfer(plan.IntegratedSha, plan.BaseSha, plan.SourceSha);
        CompareExchange(plan.BaseBranch, plan.IntegratedSha, plan.BaseSha, plan.TopicBranch, plan.SourceSha);
        Check(Head(destination, plan.BaseBranch) == plan.IntegratedSha, "Integration could not be confirmed.");
        return plan.IntegratedSha;
    }

    public GitObservation Observe(GitPlan plan)
    {
        Validate();
        var current = Head(destination, plan.BaseBranch);
        var topic = HeadOrNull(destination, plan.TopicBranch);
        ValidatePlan(plan, topic);
        Check(topic == null || topic == plan.SourceSha, "Deployment topic changed.");
        var unchanged = plan.BaseSha == plan.SourceSha;
        if (unchanged)
        {
            Check(current == plan.BaseSha, "Unchanged member has moved.");
            return new(current, topic, true, true, false, null);
        }
        bool pushed = topic == plan.SourceSha;
        if (current == plan.BaseSha) return new(current, topic, pushed, false, false, null);
        Check(pushed || current != plan.IntegratedSha, "Integrated delivery topic is missing.");
        if (current == plan.IntegratedSha) return new(current, topic, pushed, true, false, null);

        // Ignore arbitrary revert messages. Recognize only a deterministic compensation
        // of this exact integration, with the observed first parent and verified tree.
        Check(Ancestor(destination, plan.BaseSha, current), "Remote base history was rewritten.");
        var history = Git(destination, "log", "--first-parent", "--format=%H%x09%P%x09%s",
            plan.BaseSha + ".." + current, "--").Split('\n', StringSplitOptions.RemoveEmptyEntries);
        var rows = history.Select(line => line.Split('\t', 3)).ToArray();
        if (!rows.Any(r => r[0] == plan.IntegratedSha))
        {
            // A merge may retain our change through its second parent. The
            // first-parent log is sufficient for attribution, never for absence.
            var reachable = Git(destination, "rev-list", plan.BaseSha + ".." + current, "--")
                .Split('\n', StringSplitOptions.RemoveEmptyEntries).ToHashSet(StringComparer.Ordinal);
            Check(!plan.IntegratedCommits.Concat(plan.Commits).Any(reachable.Contains),
                "Partial or non-first-parent delivery. Reconciliation required.");
            return new(current, topic, pushed, false, false, null);
        }
        Check(pushed, "Integrated delivery topic is missing.");
        var reversals = rows.Where(r => r.Length == 3 && r[2] == RevertSubject(plan)).ToArray();
        Check(reversals.Length <= 1, "Multiple compensation records.");
        if (reversals.Length == 0) return new(current, topic, pushed, true, false, null);
        var candidate = reversals[0];
        var parent = ObjectId(candidate[1]);
        Check(Ancestor(destination, plan.IntegratedSha, parent), "Unexpected compensation ancestry.");
        Import(destination, parent, plan.IntegratedSha);
        Check(Compensate(plan, parent) == candidate[0], "Compensation identity does not match its claimed effect.");
        return new(current, topic, pushed, true, true, candidate[0]);
    }

    public string Rollback(GitPlan plan)
    {
        var state = Observe(plan);
        if (plan.SourceSha == plan.BaseSha || !state.Integrated) return state.BaseTip;
        if (state.Reverted)
        {
            Check(Recovered(plan, state), "Recovery was superseded by later changes.");
            return state.RevertSha!;
        }

        // Reverse only the integrated delta, taking the observed tip as our parent.
        // A conflict leaves all heads unchanged, including any later unrelated work.
        Import(destination, state.BaseTip, plan.IntegratedSha);
        string reversal = Compensate(plan, state.BaseTip);
        Transfer(reversal, state.BaseTip);
        CompareExchange(plan.BaseBranch, reversal, state.BaseTip, plan.TopicBranch, plan.SourceSha);
        Check(VerifyRecovered(plan), "Rollback could not be verified.");
        return reversal;
    }

    public bool VerifyRecovered(GitPlan plan) => Recovered(plan, Observe(plan));

    private bool Recovered(GitPlan plan, GitObservation state)
    {
        if (plan.SourceSha == plan.BaseSha) return state.BaseTip == plan.BaseSha;
        if (!state.Integrated) return state.BaseTip == plan.BaseSha;
        if (state.RevertSha == null) return false;
        if (state.RevertSha == state.BaseTip) return true;
        var paths = ChangedPaths(plan.BaseSha, plan.IntegratedSha);
        return !ChangedPaths(state.RevertSha, state.BaseTip).Any(paths.Contains);
    }

    private HashSet<string> ChangedPaths(string a, string b) => Git(destination, "diff", "--no-ext-diff",
        "--no-textconv", "--no-renames", "--name-only", "-z", a, b, "--")
        .Split('\0', StringSplitOptions.RemoveEmptyEntries).ToHashSet(StringComparer.OrdinalIgnoreCase);

    private static string RevertSubject(GitPlan p) => "VAW compensate " + p.OperationId + " " + p.IntegratedSha;

    private string Compensate(GitPlan p, string parent)
    {
        var tree = MergeTree(parent, p.BaseSha, p.IntegratedSha);
        var reversal = Commit(tree, parent, null, RevertSubject(p), Epoch(parent));
        // A three-way reverse merge must also round-trip to the pre-compensation tree.
        Check(MergeTree(reversal, p.IntegratedSha, p.BaseSha) == Tree(parent),
            "Compensation would alter independent work.");
        return reversal;
    }

    private void ValidatePlan(GitPlan plan, string? topic)
    {
        if (prepared.Contains(PlanKey(plan)) && Directory.Exists(stage)) return;
        Check(plan.BaseSha.Length == plan.SourceSha.Length, "Git object formats differ.");
        Check(plan.Strategy is "merge" or "squash" or "rebase", "Unknown merge strategy.");
        Check(Regex.IsMatch(plan.OperationId, @"\A[a-zA-Z0-9./:_-]{1,200}\z"), "Invalid operation ID.");
        Check(plan.BaseSha == plan.SourceSha || !plan.BaseBranch.Equals(plan.TopicBranch, StringComparison.OrdinalIgnoreCase),
            "Topic cannot replace the base.");
        // Reconstruct from the immutable pushed input even when the staging cache was lost.
        var expected = Build(plan.BaseBranch, plan.TopicBranch, ObjectId(plan.SourceSha), plan.Strategy,
            plan.OperationId, ObjectId(plan.BaseSha), topic == plan.SourceSha ? destination : source);
        Check(expected.IntegratedSha == plan.IntegratedSha && expected.TreeSha == plan.TreeSha &&
              expected.Commits.SequenceEqual(plan.Commits) && expected.IntegratedCommits.SequenceEqual(plan.IntegratedCommits),
            "Delivery record does not match the Git inputs.");
        Remember(plan);
    }

    private static string PlanKey(GitPlan plan) =>
        Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(plan)));
    private void Remember(GitPlan plan) => prepared.Add(PlanKey(plan));

    private GitPlan Build(string baseBranch, string topicBranch, string sourceSha, string strategy,
        string operationId, string baseSha, string sourceRepo)
    {
        EnsureStage(baseSha.Length);
        Import(destination, baseSha);
        Import(sourceRepo, sourceSha, baseSha);
        if (sourceSha == baseSha)
            return new(baseBranch, topicBranch, strategy, operationId, baseSha, sourceSha, [], [], baseSha, Tree(baseSha));

        var rows = Git(stage, "rev-list", "--topo-order", "--reverse", "--parents", baseSha + ".." + sourceSha, "--")
            .Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(line => line.Split(' ')).ToArray();
        Check(rows.Length > 0, "Source is behind its base.");
        var commits = rows.Select(r => ObjectId(r[0])).ToArray();
        var integrated = new List<string>();
        string route = Slash(Path.GetRelativePath(root, destination)) + "\n" + baseBranch + "\n" + topicBranch;
        var scope = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(route)));
        long epoch = Math.Max(Epoch(baseSha), Epoch(sourceSha));
        if (strategy == "rebase")
        {
            Check(rows.All(r => r.Length == 2) && Ancestor(stage, rows[0][1], baseSha),
                "Rebase requires linear source commits with a common base.");
            string parent = baseSha;
            foreach (var row in rows)
            {
                var tree = MergeTree(parent, row[0], row[1]);
                parent = Commit(tree, parent, null, $"VAW rebase {operationId} {row[0]} {scope}", epoch++);
                integrated.Add(parent);
            }
        }
        else
        {
            var tree = MergeTree(baseSha, sourceSha);
            integrated.Add(Commit(tree, baseSha, strategy == "merge" ? sourceSha : null,
                $"VAW {strategy} {operationId} {sourceSha} {scope}", epoch));
        }
        var result = integrated[^1];
        return new(baseBranch, topicBranch, strategy, operationId, baseSha, sourceSha,
            commits, integrated.ToArray(), result, Tree(result));
    }

    private string Tree(string commit) => ObjectId(Git(stage, "rev-parse", commit + "^{tree}"));

    private long Epoch(string commit) =>
        checked(long.Parse(Git(stage, "show", "-s", "--format=%ct", commit, "--"),
            System.Globalization.CultureInfo.InvariantCulture) + 1);

    private bool Ancestor(string repo, string a, string b) =>
        Git(repo, "merge-base", ObjectId(a), ObjectId(b)) == a;

    private string MergeTree(string left, string right, string? mergeBase = null)
    {
        List<string> args = ["merge-tree", "--write-tree"];
        if (mergeBase != null) args.Add("--merge-base=" + mergeBase);
        args.Add(left);
        args.Add(right);
        return ObjectId(Git(stage, args.ToArray()).Split('\n')[0]);
    }

    // A reproducible laboratory identity and timestamp allow recovery without a local clone of the result.
    private string Commit(string tree, string parent, string? second, string subject, long epoch)
    {
        List<string> args = ["commit-tree", tree, "-p", parent];
        if (second != null) args.AddRange(["-p", second]);
        args.AddRange(["-m", subject]);
        return ObjectId(Run(stage, args, epoch: epoch));
    }

    private void CompareExchange(string target, string next, string expected, string guard, string guardSha)
    {
        var request = $"verify refs/heads/{guard} {guardSha}\nupdate refs/heads/{target} {next} {expected}\n";
        Run(destination, ["update-ref", "--no-deref", "--stdin"], input: request);
    }

    private void Transfer(string commit, params string[] known)
    {
        // Transport objects first. Publishing the branch is a separate local Git transaction
        // that checks both heads atomically, including all-zero expected IDs for new topics.
        var reference = "refs/vaw/objects/" + ObjectId(commit);
        var stored = Git(destination, "for-each-ref", "--format=%(objectname)", reference);
        if (stored == commit) return;
        Check(stored.Length == 0, "Unexpected existing object transfer ref.");
        ImportPack(stage, destination, commit, known);
        Git(destination, "update-ref", "--no-deref", reference, commit, new string('0', commit.Length));
        Check(Git(destination, "rev-parse", "--verify", reference) == commit, "Object transfer mismatch.");
    }

    private bool HasCommit(string repo, string commit) => Run(repo, ["cat-file", "--batch-check"],
        input: ObjectId(commit) + "\n").StartsWith(commit + " commit ", StringComparison.Ordinal);

    private void Import(string repo, string commit, params string[] known)
    {
        if (!HasCommit(stage, commit))
            ImportPack(repo, stage, commit, known.Where(id => HasCommit(repo, id)).ToArray());
    }

    // Connect native Git pack processes directly. No network, MSYS shell or inherited
    // URL can participate. The receiving process checks the pack before ref publication.
    private void ImportPack(string sender, string receiver, string commit, string[] known)
    {
        var request = ObjectId(commit) + "\n" + string.Concat(known.Select(id => "^" + ObjectId(id) + "\n"));
        using var exporter = Start(sender, ["pack-objects", "--stdout", "--revs", "--quiet", "--threads=2"]);
        using var importer = Start(receiver, ["index-pack", "--stdin", "--strict", "--threads=2"]);
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(4));
        var diagnostics = exporter.StandardError.ReadToEndAsync();
        var importErrors = importer.StandardError.ReadToEndAsync();
        var result = importer.StandardOutput.ReadToEndAsync();
        try
        {
            exporter.StandardInput.Write(request);
            exporter.StandardInput.Close();
            exporter.StandardOutput.BaseStream.CopyToAsync(importer.StandardInput.BaseStream, timeout.Token)
                .GetAwaiter().GetResult();
            importer.StandardInput.Close();
            Task.WhenAll(exporter.WaitForExitAsync(timeout.Token), importer.WaitForExitAsync(timeout.Token))
                .GetAwaiter().GetResult();
            Check(exporter.ExitCode == 0 && importer.ExitCode == 0,
                $"Git pack transfer failed. {diagnostics.Result.Trim()} {importErrors.Result.Trim()}");
            Check(result.Result.StartsWith("pack\t", StringComparison.Ordinal) && HasCommit(receiver, commit),
                "Missing or invalid transferred commit.");
        }
        finally
        {
            if (!exporter.HasExited) exporter.Kill(entireProcessTree: true);
            if (!importer.HasExited) importer.Kill(entireProcessTree: true);
        }
    }

    private string Head(string repo, string branch) =>
        HeadOrNull(repo, branch) ?? throw new InvalidOperationException("Missing branch " + branch + ".");

    private string? HeadOrNull(string repo, string branch)
    {
        Branch(branch);
        var reference = "refs/heads/" + branch;
        var output = Git(repo, "for-each-ref", "--format=%(refname)%09%(objectname)%09%(objecttype)%09%(symref)", reference);
        if (output.Length == 0) return null;
        var parts = output.Split('\t');
        Check(parts.Length == 4 && parts[0] == reference && parts[2] == "commit" && parts[3] == "",
            "Expected one direct branch reference.");
        return ObjectId(parts[1]);
    }

    private static void Branch(string value)
    {
        Check(Regex.IsMatch(value, @"\A[a-zA-Z0-9_][a-zA-Z0-9_./-]{0,240}\z") &&
              !value.Contains("..") && value.Split('/').All(part => part.Length != 0 &&
                  !part.StartsWith('.') && !part.EndsWith('.') && !part.EndsWith(".lock", StringComparison.OrdinalIgnoreCase)),
            "Invalid branch name.");
    }

    private static string ObjectId(string value)
    {
        Check(Regex.IsMatch(value, @"\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z"), "Expected a full Git object ID.");
        return value;
    }

    private void EnsureStage(int length)
    {
        CheckPath(stage);
        if (!Directory.Exists(stage))
        {
            Directory.CreateDirectory(Path.GetDirectoryName(stage)!);
            var temporary = stage + "." + Guid.NewGuid().ToString("N");
            Directory.CreateDirectory(temporary);
            File.WriteAllText(Path.Combine(temporary, "HEAD"), "ref: refs/heads/main\n");
            Git(temporary, "init", "--bare", "--template=", "--quiet",
                length == 64 ? "--object-format=sha256" : "--object-format=sha1");
            Directory.Move(temporary, stage);
        }
        ValidateRepository(stage, true);
    }

    private static string Slash(string path) => path.Replace('\\', '/');

    private static string Absolute(string path)
    {
        Check(path.Length > 2 && Path.IsPathFullyQualified(path) && !path.StartsWith(@"\\") && !path.StartsWith("//") &&
              path.AsSpan(2).IndexOf(':') == -1 && !path.Any(char.IsControl), "Expected an absolute local path.");
        return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
    }

    private static bool Inside(string parent, string path) =>
        string.Equals(parent, path, Paths) || path.StartsWith(
            Path.EndsInDirectorySeparator(parent) ? parent : parent + Path.DirectorySeparatorChar, Paths);

    private string Child(string value)
    {
        var path = Absolute(value);
        Check(Inside(root, path) && !string.Equals(root, path, Paths), "Repository must be inside the laboratory.");
        CheckPath(path);
        return path;
    }

    private static void CheckPath(string path)
    {
        for (var dir = new DirectoryInfo(path); dir != null; dir = dir.Parent)
        {
            if (!dir.Exists)
            {
                Check(dir.LinkTarget == null && !File.Exists(dir.FullName), "Invalid Git directory.");
                continue;
            }
            Check((dir.Attributes & FileAttributes.ReparsePoint) == 0, "Linked Git path rejected.");
        }
    }

    private void Validate()
    {
        CheckPath(scratch);
        Directory.CreateDirectory(scratch);
        ValidateRepository(Path.Combine(source, ".git"), false);
        ValidateRepository(destination, true);
        CheckPath(stage);
        if (Directory.Exists(stage)) ValidateRepository(stage, true);
    }

    private void ValidateRepository(string gitDir, bool bare)
    {
        CheckPath(gitDir);
        var config = Path.Combine(gitDir, "config");
        Check(Directory.Exists(Path.Combine(gitDir, "objects")) && File.Exists(config),
            "An independent Git repository is required.");
        // A caller-supplied clone must not redirect local object access or launch helpers.
        foreach (var item in new[] { "commondir", "gitdir", "config.worktree", "shallow",
            "objects/info/alternates", "objects/info/http-alternates", "info/grafts", "refs/replace", "worktrees" })
            Check(!Path.Exists(Path.Combine(gitDir, item)), "Unsupported shared or partial repository.");
        var pending = new Stack<DirectoryInfo>();
        pending.Push(new DirectoryInfo(gitDir));
        while (pending.TryPop(out var directory))
        {
            foreach (var entry in directory.EnumerateFileSystemInfos())
            {
                Check((entry.Attributes & FileAttributes.ReparsePoint) == 0, "Link inside Git metadata.");
                if (directory.Name.Equals("hooks", StringComparison.OrdinalIgnoreCase))
                    Check(entry.Name.EndsWith(".sample", StringComparison.OrdinalIgnoreCase), "Active repository hook.");
                if (entry is DirectoryInfo child) pending.Push(child);
            }
        }
        var hash = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(config)));
        if (configs.TryGetValue(config, out var previous) && previous == hash) return;
        var names = Git(gitDir, "config", "--file", "config", "--no-includes", "--name-only", "--list", "--null");
        foreach (var name in names.Split('\0', StringSplitOptions.RemoveEmptyEntries))
        {
            Check(Regex.IsMatch(name, @"\A(core\.(repositoryformatversion|bare|filemode|symlinks|ignorecase|logallrefupdates|autocrlf|longpaths|eol|safecrlf)|user\.(name|email)|commit\.gpgsign|extensions\.objectformat|remote\.[A-Za-z0-9_-]+\.(url|pushurl|fetch|tagopt)|branch\..+\.(remote|merge|description))\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant),
                "Unexpected Git configuration key " + name + ".");
            if (name.EndsWith(".url", StringComparison.OrdinalIgnoreCase) ||
                name.EndsWith(".pushurl", StringComparison.OrdinalIgnoreCase))
            {
                var url = Absolute(Git(gitDir, "config", "--file", "config", "--no-includes", "--get-all", name));
                if (!Inside(root, url) && Path.GetPathRoot(root)!.Equals(@"V:\", Paths))
                {
                    // The lab launcher mounts its private root as V:. Git reports physical paths.
                    var canonical = Absolute(Git(gitDir, "rev-parse", "--absolute-git-dir"));
                    var suffix = Path.GetRelativePath(root, gitDir);
                    Check(canonical.EndsWith(Path.DirectorySeparatorChar + suffix, Paths), "Unexpected lab mapping.");
                    var physicalRoot = Path.TrimEndingDirectorySeparator(canonical[..^suffix.Length]);
                    Check(Inside(physicalRoot, url), "External clone URL.");
                    url = Path.Combine(root, Path.GetRelativePath(physicalRoot, url));
                }
                Check(Directory.Exists(Child(url)), "External or missing clone origin.");
            }
        }
        Check(Git(gitDir, "config", "--file", "config", "--no-includes", "--bool", "--get", "core.bare")
              == (bare ? "true" : "false"), "Wrong repository type.");
        configs[config] = hash;
    }

    private string Git(string at, params string[] args) => Run(at, args);

    private Process Start(string at, IEnumerable<string> args, long? epoch = null)
    {
        string git = OperatingSystem.IsWindows()
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "cmd", "git.exe")
            : "/usr/bin/git";
        Check(Path.IsPathFullyQualified(git) && File.Exists(git), "System Git executable unavailable.");
        var start = new ProcessStartInfo(git)
        {
            WorkingDirectory = at,
            UseShellExecute = false,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
            StandardInputEncoding = new UTF8Encoding(false),
            StandardOutputEncoding = new UTF8Encoding(false),
            StandardErrorEncoding = new UTF8Encoding(false)
        };
        var env = start.Environment;
        env.Clear();
        if (OperatingSystem.IsWindows())
        {
            var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            env["SystemRoot"] = windows;
            env["WINDIR"] = windows;
            env["PATH"] = Path.GetDirectoryName(git) + ";" + Path.Combine(windows, "System32");
        }
        else env["PATH"] = "/usr/bin:/bin";
        env["LANG"] = env["LC_ALL"] = "C";
        env["HOME"] = env["USERPROFILE"] = env["XDG_CONFIG_HOME"] = scratch;
        env["TEMP"] = env["TMP"] = env["TMPDIR"] = scratch;
        env["GIT_CONFIG_NOSYSTEM"] = env["GIT_ATTR_NOSYSTEM"] = env["GIT_NO_REPLACE_OBJECTS"] = "1";
        env["GIT_CONFIG_GLOBAL"] = OperatingSystem.IsWindows() ? "NUL" : "/dev/null";
        env["GIT_OPTIONAL_LOCKS"] = env["GIT_TERMINAL_PROMPT"] = "0";
        env["GIT_ALLOW_PROTOCOL"] = "file";
        env["GIT_CEILING_DIRECTORIES"] = root;
        env["GIT_AUTHOR_NAME"] = env["GIT_COMMITTER_NAME"] = "VAW deployment laboratory";
        env["GIT_AUTHOR_EMAIL"] = env["GIT_COMMITTER_EMAIL"] = "vaw-lab@example.invalid";
        if (epoch.HasValue) env["GIT_AUTHOR_DATE"] = env["GIT_COMMITTER_DATE"] = $"@{epoch} +0000";
        foreach (var option in new[] { "core.hooksPath=/dev/null", "core.fsmonitor=false", "maintenance.auto=false",
            "gc.auto=0", "commit.gpgSign=false", "push.gpgSign=false", "fetch.writeCommitGraph=false",
            "protocol.allow=never", "protocol.file.allow=always", "core.longpaths=true", "credential.helper=",
            "safe.directory=" + Slash(source), "safe.directory=" + Slash(destination), "safe.directory=" + Slash(stage) })
        {
            start.ArgumentList.Add("-c");
            start.ArgumentList.Add(option);
        }
        foreach (string arg in args) start.ArgumentList.Add(arg);
        return Process.Start(start) ?? throw new InvalidOperationException("Git did not start.");
    }

    private string Run(string at, IEnumerable<string> args, string? input = null, long? epoch = null)
    {
        using var process = Start(at, args, epoch);
        var output = process.StandardOutput.ReadToEndAsync();
        var error = process.StandardError.ReadToEndAsync();
        if (input != null) process.StandardInput.Write(input);
        process.StandardInput.Close();
        if (!process.WaitForExit(120_000))
        {
            process.Kill(entireProcessTree: true);
            throw new InvalidOperationException("Git timed out. Reconcile the destination before retrying.");
        }
        string message = error.GetAwaiter().GetResult().Trim();
        string result = output.GetAwaiter().GetResult().TrimEnd('\r', '\n').Replace("\r\n", "\n");
        if (process.ExitCode != 0 || message.Contains("broken ref", StringComparison.OrdinalIgnoreCase))
        {
            string diagnostic = message.Length == 0 ? "Conflicting trees or unavailable object." : message;
            throw new InvalidOperationException($"Git {args.First()} failed ({process.ExitCode}). " +
                diagnostic[..Math.Min(600, diagnostic.Length)]);
        }
        return result;
    }

    private static void Check(bool valid, string message)
    {
        if (!valid) throw new InvalidOperationException(message);
    }
}
