using System.Globalization;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

// A deployment recipe pins these non-secret settings. App keys, local paths,
// registry credentials and deployment permissions are never read from it.
internal sealed record HostedWorkflow(long Id, string Path, string Blob, long PublisherId,
    string CandidateEvent, string IntegratedEvent, Dictionary<string,string> CandidateInputs,
    Dictionary<string,string> IntegratedInputs)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    [System.Diagnostics.CodeAnalysis.DisallowNull]
    public WorkflowHandoff? Handoff { get; init; }

    internal void Validate()
    {
        Wire.Require(Id > 0 && PublisherId > 0 &&
            Regex.IsMatch(Path, @"\A\.github/workflows/[A-Za-z0-9_-][A-Za-z0-9_.-]*\.ya?ml\z") &&
            !Path.Contains("..") && Blob.Length == 40 && Wire.Commit(Blob) &&
            CandidateEvent is "pull_request" or "push" or "workflow_dispatch" &&
            IntegratedEvent is "push" or "workflow_dispatch", "Invalid workflow binding.");
        foreach (var (trigger, values) in new[] { (CandidateEvent, CandidateInputs), (IntegratedEvent, IntegratedInputs) })
        {
            Wire.Require(values.Count == 0 || trigger == "workflow_dispatch", "Invalid workflow inputs.");
            ValidateInputs(values);
        }
        Handoff?.Validate(this);
    }

    internal static void ValidateInputs(Dictionary<string,string> values) =>
        Wire.Require(values.Count <= 25 && Wire.Bytes(values).Length <= 65535 &&
            values.All(v => Regex.IsMatch(v.Key, @"\A[A-Za-z0-9_-]{1,80}\z") && v.Value != null &&
                v.Value.Length <= 4096 && !v.Value.Any(char.IsControl)), "Invalid workflow inputs.");
}

internal sealed record HostedMember(string Member, HostedRepository Repository, HostedWorkflow[] Workflows,
    string? FeedIdentity, Dictionary<string,string> NuGetPackages);

internal sealed record GitHubCliBinding(string Contract, string Scope, long AccountId, HostedMember[] Members);

internal sealed record GitHubBinding(string Contract, string Scope, string ClientId, long InstallationId,
    long BotUserId, HostedMember[] Members)
{
    public const string RecipePath = "bindings/github.json";

    // Preserve the original App document and receipt bytes. Both authentication
    // modes prove a numeric user ID for authored PRs, CI events and releases.
    [System.Text.Json.Serialization.JsonIgnore]
    internal long ActorId => BotUserId;

    public static GitHubBinding Load(Store files, Policy policy, string? cliGovernance = null)
    {
        string path = cliGovernance == null ? RecipePath : DeploymentWorker.CliBindingPath(cliGovernance);
        var recipe = policy.Recipes.SingleOrDefault(r => r.Path == path)
            ?? throw new InvalidDataException("A pinned GitHub binding is required.");
        var bytes = File.ReadAllBytes(files.Resolve(path));
        Wire.Require(Wire.Sha(bytes) == recipe.Sha256, "GitHub binding changed.");
        GitHubBinding binding;
        if (cliGovernance == null)
        {
            binding = Wire.Parse<GitHubBinding>(bytes);
            Wire.Require(binding.Contract == "deployment/github/1" && binding.InstallationId > 0 &&
                binding.ClientId.Length > 0, "Invalid GitHub App binding.");
        }
        else
        {
            var cli = Wire.Parse<GitHubCliBinding>(bytes);
            Wire.Require(cli.Contract == "deployment/github-cli/1" &&
                !policy.Recipes.Any(r => r.Path == RecipePath), "Invalid or ambiguous GitHub CLI binding.");
            binding = new(cli.Contract, cli.Scope, "", 0, cli.AccountId, cli.Members);
        }
        Wire.Require(binding.ActorId > 0 && binding.Scope == policy.Scope &&
            Wire.Same(Wire.Unique(binding.Members.Select(b => b.Member), "GitHub member"), policy.Membership) &&
            binding.Members.Select(b => b.Repository.Id).Distinct().Count() == binding.Members.Length,
            "Invalid GitHub installation or member set.");
        foreach (var member in binding.Members)
        {
            member.Repository.Validate();
            var target = policy.Members.Single(m => m.Id == member.Member);
            Wire.Require(target.RetainRelease == null || member.FeedIdentity == null,
                "Retained releases cannot publish to a feed.");
            Wire.Require(target.Remote == member.Repository.FullName &&
                (member.FeedIdentity == null ? member.NuGetPackages.Count == 0 :
                    !string.IsNullOrWhiteSpace(member.FeedIdentity) && member.NuGetPackages.Count > 0),
                "Unbound GitHub destination or package feed.");
            Wire.Unique(member.Workflows.Select(w => w.Path), "workflow path", true);
            Wire.Require(member.Workflows.Select(w => w.Id).Distinct().Count() == member.Workflows.Length &&
                Wire.Same(member.Workflows.Select(w => w.Path), target.Checks.Select(c => c.Workflow).Distinct()),
                "Hosted checks and workflows differ.");
            foreach (var workflow in member.Workflows)
            {
                workflow.Validate();
                workflow.Handoff?.Producer(binding, policy, target);
                Wire.Require(target.Checks.Where(c => c.Workflow == workflow.Path)
                    .All(c => c.Publisher == workflow.PublisherId.ToString(CultureInfo.InvariantCulture)),
                    "Untrusted hosted check publisher.");
            }
        }
        return binding;
    }
}
