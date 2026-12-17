using System.Globalization;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

// A deployment recipe pins these non-secret settings. App keys, local paths,
// registry credentials and deployment permissions are never read from it.
internal sealed record HostedWorkflow(long Id, string Path, string Blob, long PublisherId,
    string CandidateEvent, string IntegratedEvent, Dictionary<string,string> CandidateInputs,
    Dictionary<string,string> IntegratedInputs)
{
    internal void Validate()
    {
        Wire.Require(Id > 0 && PublisherId > 0 &&
            Regex.IsMatch(Path, @"\A\.github/workflows/[A-Za-z0-9_-][A-Za-z0-9_.-]*\.ya?ml\z") &&
            !Path.Contains("..") && Blob.Length == 40 && Wire.Commit(Blob) &&
            CandidateEvent is "pull_request" or "push" or "workflow_dispatch" &&
            IntegratedEvent is "push" or "workflow_dispatch", "Invalid workflow binding.");
        foreach (var (trigger, values) in new[] { (CandidateEvent, CandidateInputs), (IntegratedEvent, IntegratedInputs) })
            Wire.Require((values.Count == 0 || trigger == "workflow_dispatch") && values.Count <= 25 &&
                Wire.Bytes(values).Length <= 65535 &&
                values.All(v => Regex.IsMatch(v.Key, @"\A[A-Za-z0-9_-]{1,80}\z") && v.Value != null &&
                    v.Value.Length <= 4096 && !v.Value.Any(char.IsControl)),
                "Invalid workflow inputs.");
    }
}

internal sealed record HostedMember(string Member, HostedRepository Repository, HostedWorkflow[] Workflows,
    string? FeedIdentity, Dictionary<string,string> NuGetPackages);

internal sealed record GitHubBinding(string Contract, string Scope, string ClientId, long InstallationId,
    long BotUserId, HostedMember[] Members)
{
    public const string RecipePath = "bindings/github.json";

    public static GitHubBinding Load(Store files, Policy policy)
    {
        var recipe = policy.Recipes.SingleOrDefault(r => r.Path == RecipePath)
            ?? throw new InvalidDataException("A pinned GitHub binding is required.");
        var bytes = File.ReadAllBytes(files.Resolve(RecipePath));
        Wire.Require(Wire.Sha(bytes) == recipe.Sha256, "GitHub binding changed.");
        var binding = Wire.Parse<GitHubBinding>(bytes);
        Wire.Require(binding.Contract == "deployment/github/1" && binding.Scope == policy.Scope &&
            binding.InstallationId > 0 && binding.BotUserId > 0 && binding.ClientId.Length > 0 &&
            Wire.Same(Wire.Unique(binding.Members.Select(b => b.Member), "GitHub member"), policy.Membership) &&
            binding.Members.Select(b => b.Repository.Id).Distinct().Count() == binding.Members.Length,
            "Invalid GitHub installation or member set.");
        foreach (var member in binding.Members)
        {
            member.Repository.Validate();
            var target = policy.Members.Single(m => m.Id == member.Member);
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
                Wire.Require(target.Checks.Where(c => c.Workflow == workflow.Path)
                    .All(c => c.Publisher == workflow.PublisherId.ToString(CultureInfo.InvariantCulture)),
                    "Untrusted hosted check publisher.");
            }
        }
        return binding;
    }
}
