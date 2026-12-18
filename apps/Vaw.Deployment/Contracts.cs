using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

public sealed record CheckPolicy(string Name, string Publisher, string Workflow);
public sealed record RetainedRelease(string Id, string Tag, string Version, string Commit);
public sealed record Target(string Id, string Repository, string SourceBranch, string Remote,
    string BaseBranch, string MergeMethod, string Package, string[] DependsOn, CheckPolicy[] Checks,
    string[] Platforms, string[] Configurations, string[] Tests, string CiExemption = "")
{
    // Preserve the exact policy bytes of earlier deployment/1 receipts.
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    [System.Diagnostics.CodeAnalysis.DisallowNull]
    public CiWaitPolicy? CiWait { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    [System.Diagnostics.CodeAnalysis.DisallowNull]
    public RetainedRelease? RetainRelease { get; init; }
}
public sealed record Consumer(string Id, string[] Products);
public sealed record Recipe(string Path, string Sha256);
public sealed record Policy(string ContractId, string Scope, string Mode, long Revision, Target[] Members,
    Consumer[] Consumers, Recipe[] Recipes, int MaxRetries, int TimeoutSeconds,
    string[] AllowedEffects, string[] Membership, string? ParentWorkspace = null);
public sealed record Source(string Id, string Head, string Base, string Version, string Topic);
public sealed record Request(string Id, int Attempt, string PolicyHash, long ExpectedGeneration,
    string PreviousSnapshot, Source[] Sources, string? Supersedes = null)
{
    public string Key => $"{Id}-{Attempt}";
}

public sealed record FilePin(string Path, string Sha256, long Length);
public sealed record DependencyUse(string Version, string Commit, FilePin[] Inputs, FilePin Evidence);
public sealed record BuildProof(string Project, string SourceSha, string Tree, string Toolchain,
    string Platform, string Configuration, string[] Tests, FilePin Evidence, FilePin[] Artifacts,
    Dictionary<string, string> Consumed, string? Abi = null)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public Dictionary<string, DependencyUse>? Resolved { get; init; }
}
public sealed record Package(string Id, string Version, string Commit, string Tree, BuildProof[] Builds)
{
    [JsonIgnore] public string Digest => Wire.Hash(Builds.SelectMany(x => x.Artifacts)
        .Select(f => new { Name = System.IO.Path.GetFileName(f.Path), f.Sha256, f.Length }).ToArray());
}
public sealed record Snapshot(string Scope, string Policy, Dictionary<string, Package> Packages)
{
    [JsonIgnore] public string Identity => Wire.Hash(this);
}
public sealed record Selection(long Generation, Snapshot Snapshot);
public sealed record Approval(string Scope, string Attempt, string Snapshot, string Policy, string Authority);
public sealed record CheckRun(string Name, string Publisher, string Workflow, string Run, int Attempt, string Head,
    string Base, string State, string Evidence)
{
    [JsonIgnore] public bool Queued => State is "pending" or "queued" or "waiting" or "requested";
    [JsonIgnore] public bool Running => State is "running" or "in_progress";
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public DateTimeOffset? QueuedAt { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public DateTimeOffset? StartedAt { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public HostedCheck? Hosted { get; init; }
}
public sealed record HostedCheck(long RepositoryId, long WorkflowId, long JobId, long CheckId,
    string Event, string WorkflowHead, string CheckedSha, string? PreviewSha, string Tree,
    int RunAttempt, string WorkflowState, string JobState);
public sealed record Pull(string Number, string Head, string Base, string State);
public sealed record Release(string Id, string Version, string Tag, string Target, string Digest,
    Dictionary<string, string> Assets, string Visibility);

public static class Wire
{
    public static readonly JsonSerializerOptions Format = new(JsonSerializerDefaults.General)
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        AllowDuplicateProperties = false, MaxDepth = 80,
        RespectRequiredConstructorParameters = true, RespectNullableAnnotations = true
    };
    public static byte[] Bytes<T>(T value) => JsonSerializer.SerializeToUtf8Bytes(value, Format);
    public static T Parse<T>(byte[] bytes) => JsonSerializer.Deserialize<T>(bytes, Format)
        ?? throw new InvalidDataException("Missing document.");
    public static string Sha(byte[] data) => Convert.ToHexStringLower(SHA256.HashData(data));
    public static string Hash<T>(T value) => Sha(Bytes(value));
    public static string FileHash(string path)
    {
        using var f = File.OpenRead(path);
        return Convert.ToHexStringLower(SHA256.HashData(f));
    }

    public static void Require(bool condition, string reason)
    {
        if (!condition) throw new InvalidDataException(reason);
    }

    public static bool IsId(string value) => value is not null &&
        Regex.IsMatch(value, @"\A[a-z0-9][a-z0-9_-]{0,63}\z", RegexOptions.CultureInvariant) &&
        !Regex.IsMatch(value, @"\A(con|prn|aux|nul|com[1-9]|lpt[1-9])\z");
    public static bool Digest(string s) => s is not null && Regex.IsMatch(s, @"\A[a-f0-9]{64}\z");
    public static bool Commit(string s) => Digest(s) || s is not null && Regex.IsMatch(s, @"\A[a-f0-9]{40}\z");
    public static string[] Unique(IEnumerable<string> values, string label, bool allowEmpty = false)
    {
        var a = values.ToArray();
        Require((allowEmpty || a.Length > 0) && a.All(x => !string.IsNullOrWhiteSpace(x)) &&
            a.Length == a.Distinct(StringComparer.OrdinalIgnoreCase).Count(), $"Missing or duplicate {label}.");
        return a;
    }
    public static bool Same(IEnumerable<string> a, IEnumerable<string> b) =>
        a.Order(StringComparer.Ordinal).SequenceEqual(b.Order(StringComparer.Ordinal));
}

public static class Admission
{
    public static string[] RequiredEffects => ["build","push","integrate","publish","activate","recover"];
    private static void Branch(string branch)
    {
        Wire.Require(Regex.IsMatch(branch, @"\A[a-zA-Z0-9_][a-zA-Z0-9._/-]{0,190}\z") &&
            !branch.Contains("..") && !branch.EndsWith('.') && branch.Split('/').All(k =>
                k.Length > 0 && !k.StartsWith('.') && !k.EndsWith(".lock", StringComparison.OrdinalIgnoreCase)), "Unsafe branch.");
    }

    public static Target[] Order(Policy policy)
    {
        Wire.Require(policy.ContractId == "deployment/1" && Wire.IsId(policy.Scope) && policy.Revision > 0 &&
            policy.MaxRetries is >= 0 and <= 20 && policy.TimeoutSeconds is >= 1 and <= 86400, "Invalid deployment policy.");
        Wire.Require(policy.Mode is "project" or "workspace" && policy.ParentWorkspace == null &&
            (policy.Mode != "project" || policy.Members.Length == 1 && policy.Scope == policy.Members[0].Id),
            "A coordinated member cannot deploy independently.");
        Wire.Require(Wire.Same(policy.AllowedEffects, RequiredEffects), "Missing or unknown effect authority.");
        var ids = Wire.Unique(policy.Members.Select(m => m.Id), "member");
        Wire.Require(ids.All(Wire.IsId) && Wire.Same(ids, policy.Membership), "Incomplete workspace.");
        Wire.Require(policy.Members.Any(m => m.RetainRelease == null), "No publication in this deployment.");
        Wire.Unique(policy.Members.Select(m => m.Remote), "remote");
        Wire.Unique(policy.Members.Select(m => m.Repository), "repository");
        Wire.Unique(policy.Members.Select(m => m.Package), "package");
        Wire.Unique(policy.Recipes.Select(r => r.Path), "recipe");
        foreach (var recipe in policy.Recipes)
        {
            Store.Relative(recipe.Path);
            Wire.Require(Wire.Digest(recipe.Sha256), "Unpinned recipe.");
        }
        foreach (var target in policy.Members)
        {
            target.CiWait?.Validate();
            if (target.RetainRelease is { } pin)
            {
                Wire.Require(policy.Mode == "workspace" && target.SourceBranch == target.BaseBranch &&
                    target.Checks.Length > 0 && Wire.Commit(pin.Commit) &&
                    Regex.IsMatch(pin.Id, @"\A[A-Za-z0-9_-][A-Za-z0-9_.-]{0,127}\z") &&
                    Regex.IsMatch(pin.Version, @"\A[0-9]+(\.[0-9]+){1,3}(\+[a-zA-Z0-9.-]+)?\z") &&
                    pin.Tag == "v" + pin.Version && target.DependsOn.All(d =>
                        policy.Members.Any(m => m.Id == d && m.RetainRelease != null)),
                    "Retention requires a pinned stable release, unchanged dependencies and fresh workspace CI.");
            }
            Branch(target.BaseBranch);
            Branch(target.SourceBranch);
            Store.Relative(target.Repository);
            Store.Relative(target.Remote);
            Wire.Require(Wire.IsId(target.Package) && target.MergeMethod is "merge" or "squash" or "rebase",
                "Invalid package identity or integration method.");
            Wire.Unique(target.Tests, "suite");
            Wire.Unique(target.Platforms, "platform");
            Wire.Unique(target.Configurations, "configuration");
            Wire.Unique(target.DependsOn, "dependency", true);
            Wire.Require(target.DependsOn.All(ids.Contains), "Undeclared dependency.");
            Wire.Unique(target.Checks.Select(c => c.Name), "CI check", true);
            Wire.Require((target.Checks.Length > 0) == string.IsNullOrWhiteSpace(target.CiExemption) &&
                target.Checks.All(c => Wire.IsId(c.Publisher) && !string.IsNullOrWhiteSpace(c.Workflow)),
                "Declare CI or a reviewed exemption.");
        }
        Wire.Unique(policy.Consumers.Select(x => x.Id), "consumer");
        foreach (var c in policy.Consumers)
            Wire.Require(Wire.IsId(c.Id) && Wire.Unique(c.Products, "consumed product").All(ids.Contains),
                "Invalid consumer.");
        Wire.Require(ids.All(id => policy.Consumers.Any(c => c.Products.Contains(id))), "Unobserved product.");
        List<Target> order = [];
        HashSet<string> seen = [];
        while (seen.Count != ids.Length)
        {
            var ready = policy.Members.Where(m => !seen.Contains(m.Id) && m.DependsOn.All(seen.Contains))
                .OrderBy(m => m.Id, StringComparer.Ordinal).ToArray();
            Wire.Require(ready.Length > 0, "Dependency cycle.");
            order.AddRange(ready);
            seen.UnionWith(ready.Select(m => m.Id));
        }
        return order.ToArray();
    }

    public static string[] Invalidated(Policy p, params string[] changed)
    {
        var invalid = changed.ToHashSet();
        var order = Order(p);
        Wire.Require(invalid.All(x => order.Any(m => m.Id == x)), "Unknown input.");
        foreach (var m in order) if (m.DependsOn.Any(invalid.Contains)) invalid.Add(m.Id);
        return order.Select(m => m.Id).Where(invalid.Contains).ToArray();
    }

    public static void Validate(Policy p, Request r, Store files)
    {
        var order = Order(p);
        Wire.Require(Wire.IsId(r.Id) && r.Attempt is >= 1 and <= 9999 &&
            (r.Attempt == 1 ? r.Supersedes == null : r.Supersedes == $"{r.Id}-{r.Attempt - 1}") &&
            r.ExpectedGeneration >= 1 && Wire.Digest(r.PreviousSnapshot) && r.PolicyHash == Wire.Hash(p) &&
            Wire.Same(order.Select(m => m.Id), r.Sources.Select(s => s.Id)), "Invalid candidate, policy or attempt.");
        foreach (var recipe in p.Recipes)
            Wire.Require(Wire.FileHash(files.Resolve(recipe.Path)) == recipe.Sha256, "Recipe has changed.");
        foreach (var s in r.Sources)
        {
            Branch(s.Topic);
            var member = order.Single(m => m.Id == s.Id);
            if (member.RetainRelease is { } pin)
                Wire.Require(s.Head == s.Base && s.Version == pin.Version,
                    "Retained release requires an unchanged source and the selected version.");
            Wire.Require(Wire.Commit(s.Head) && Wire.Commit(s.Base) && s.Head.Length == s.Base.Length &&
                !s.Topic.Equals(member.BaseBranch, StringComparison.OrdinalIgnoreCase) &&
                Regex.IsMatch(s.Version, @"\A[0-9]+(\.[0-9]+){1,3}([-+][a-zA-Z0-9.-]+)?\z"),
                "Invalid or mutable candidate identity.");
        }
    }

    public static void Qualify(Target m, Package product, string commit, string tree, string version,
        IReadOnlyDictionary<string, Package> built, Store files)
    {
        Wire.Require(Wire.Commit(commit) && product.Id == m.Id && product.Version == version && product.Commit == commit &&
            product.Tree == tree && Wire.Commit(tree), $"Unverified source for {m.Id}.");
        Wire.Unique(product.Builds.SelectMany(b=>b.Artifacts).Select(f=>Path.GetFileName(f.Path)), "asset name");
        var required = from platform in m.Platforms from config in m.Configurations select (platform, config);
        var actual = product.Builds.Select(b => (b.Platform, b.Configuration)).ToArray();
        Wire.Require(actual.Distinct().Count() == actual.Length && required.ToHashSet().SetEquals(actual),
            "Missing or duplicate build target.");
        foreach (var b in product.Builds)
        {
            Wire.Require(!string.IsNullOrWhiteSpace(b.Toolchain) && b.Project == m.Id &&
                b.SourceSha == commit && b.Tree == tree && Wire.Same(m.Tests, b.Tests), "Build proof mismatch.");
            Wire.Require(Wire.Same(m.DependsOn, b.Consumed.Keys) &&
                m.DependsOn.All(d => b.Consumed[d] == built[d].Digest), $"Incompatible dependency in {m.Id}.");
            if (b.Resolved is { } observed)
            {
                Wire.Require(Wire.Same(m.DependsOn, observed.Keys), "Incomplete dependency observation.");
                foreach (var (id, use) in observed)
                {
                    var dependency = built[id];
                    var outputs = dependency.Builds.SelectMany(x => x.Artifacts).ToArray();
                    Wire.Require(use.Version == dependency.Version && use.Commit == dependency.Commit,
                        $"Wrong dependency version or source for {m.Id}/{id}.");
                    Wire.Unique(use.Inputs.Select(x => Path.GetFileName(x.Path)), "observed dependency input");
                    files.Check(use.Evidence);
                    foreach (var input in use.Inputs)
                    {
                        files.Check(input);
                        Wire.Require(outputs.Any(x => x.Sha256 == input.Sha256 && x.Length == input.Length &&
                            Path.GetFileName(x.Path) == Path.GetFileName(input.Path)),
                            $"Observed bytes differ for {m.Id}/{id}.");
                    }
                }
            }
            files.Check(b.Evidence);
            Wire.Unique(b.Artifacts.Select(f => f.Path), "package output");
            foreach (var f in b.Artifacts) files.Check(f);
        }
    }
}
