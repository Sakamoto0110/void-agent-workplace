using System.Security.Cryptography;

namespace Vaw.Deployment;

public sealed record DeploymentView(string Digest, State? Attempt);

// One installation-owned worker per admitted attempt. A viewer can close or
// reload without owning the worker, a credential, a writer lease or an approval.
public sealed class DeploymentWorker : IDisposable
{
    readonly Store files;
    readonly string governance;
    readonly Policy policy;
    readonly Request request;
    readonly Coordinator coordinator;
    readonly GitHubTransport? transport;
    readonly TimeProvider clock;
    readonly object sync = new();
    bool running, disposed;

    internal DeploymentWorker(Store files, string governance, Policy policy, Request request,
        IEffects effects, TimeProvider? clock = null, GitHubTransport? transport = null)
    {
        this.files = files;
        this.governance = governance;
        this.policy = Wire.Parse<Policy>(Wire.Bytes(policy));
        this.request = Wire.Parse<Request>(Wire.Bytes(request));
        this.transport = transport;
        this.clock = clock ?? TimeProvider.System;
        coordinator = new(files, governance, effects, timeProvider: this.clock);
    }

    // Never accept a token, arbitrary server URI, executable or private key path
    // from a request. Construction is offline. Open always produces a viewer,
    // even when the installation supports explicitly authorized transactions.
    public static DeploymentWorker Open(Store files, string governance, Policy policy, Request request,
        IDeploymentInstallation installation, RSA signingKey, string approvedBindingSha256,
        IReadOnlyDictionary<string, INuGetFeed>? feeds = null)
        => Create(files, governance, policy, request, installation, signingKey, approvedBindingSha256, feeds, false);

    public static DeploymentWorker OpenAuthorized(Store files, string governance, Policy policy, Request request,
        IHostedDeploymentInstallation installation, RSA signingKey, string approvedBindingSha256,
        IReadOnlyDictionary<string, INuGetFeed>? feeds = null)
        => Create(files, governance, policy, request, installation, signingKey, approvedBindingSha256, feeds, true);

    public static string CliBindingPath(string governance)
    {
        Store.Relative(governance);
        Wire.Require(governance == ".governance" || governance.EndsWith("/.governance", StringComparison.Ordinal),
            "Expected an installation governance root.");
        return governance + "/state/deployment-config/github.json";
    }

    public static void ValidateCliBinding(Store files, string governance, Policy policy, long accountId)
    {
        Admission.Order(policy);
        var binding = GitHubBinding.Load(files, policy, governance);
        Wire.Require(accountId == binding.ActorId, "Active GitHub CLI account differs from the approved identity.");
    }

    public static DeploymentWorker OpenAuthorizedCli(Store files, string governance, Policy policy, Request request,
        IHostedDeploymentInstallation installation, string approvedBindingSha256,
        IReadOnlyDictionary<string, INuGetFeed>? feeds = null)
        => Create(files, governance, policy, request, installation, null, approvedBindingSha256, feeds, true, cli: true);

    static DeploymentWorker Create(Store files, string governance, Policy policy, Request request,
        IDeploymentInstallation installation, RSA? signingKey, string approvedBindingSha256,
        IReadOnlyDictionary<string, INuGetFeed>? feeds, bool authorize, bool cli = false)
    {
        policy = Wire.Parse<Policy>(Wire.Bytes(policy));
        request = Wire.Parse<Request>(Wire.Bytes(request));
        Admission.Validate(policy, request, files);
        string? cliGovernance = cli ? governance : null;
        string bindingPath = cli ? CliBindingPath(governance) : GitHubBinding.RecipePath;
        Wire.Require(Wire.Digest(approvedBindingSha256) &&
            policy.Recipes.Any(r => r.Path == bindingPath && r.Sha256 == approvedBindingSha256),
            "GitHub binding differs from installation approval.");
        var binding = GitHubBinding.Load(files, policy, cliGovernance);
        var previous = new Journal(files, governance, request.Key).Latest?.Prior ?? installation.Selected();
        var authority = authorize ? new HostedAuthority(files, policy, request,
            (IHostedDeploymentInstallation)installation, approvedBindingSha256, cliGovernance) : null;
        var repositories = binding.Members.Select(m => m.Repository);
        var api = cli
            ? GitHubTransport.Cli(binding.ActorId, repositories, authority!)
            : new GitHubTransport(binding.ClientId, binding.InstallationId, signingKey!, repositories, authority: authority);
        try
        {
            IGitHubReleases Releases(HostedMember member, Target target, Package prior)
            {
                INuGetPromotion? nuget = null;
                if (member.FeedIdentity is { } id)
                {
                    if (feeds == null || !feeds.TryGetValue(id, out var feed) || feed.Identity != id)
                        throw new InvalidDataException("No approved NuGet provider for " + target.Id);
                    nuget = new NuGetPromotion(files, request, target.Id, feed, member.NuGetPackages, api.Recheck);
                }
                return new GitHubReleases(api, member.Repository, files, request, prior, binding.ActorId, nuget);
            }
            var effects = new GitHubEffects(files, policy, request, previous, installation, binding, api,
                (member, target) => new GitHubRepository(api, member.Repository,
                    files.Resolve(target.Repository), binding.ActorId, member.Workflows), Releases, cliGovernance);
            return new(files, governance, policy, request, effects, transport: api);
        }
        catch
        {
            api.Dispose();
            throw;
        }
    }

    public DeploymentView Inspect()
    {
        var journal = new Journal(files, governance, request.Key);
        if (journal.Latest is { } latest)
            Wire.Require(Wire.Hash(latest.Request) == Wire.Hash(request) && Wire.Hash(latest.Policy) == request.PolicyHash,
                "Unexpected deployment identity.");
        return new(journal.Previous, journal.Latest);
    }

    public async Task<State> RunAsync(string action, string previewDigest, CancellationToken stop,
        IProgress<State>? progress = null)
    {
        lock (sync)
        {
            ObjectDisposedException.ThrowIf(disposed, this);
            Wire.Require(!running, "This worker already has a pending operation.");
            running = true;
        }
        try
        {
            return await Task.Run(async () =>
            {
                stop.ThrowIfCancellationRequested();
                var view = Inspect();
                Wire.Require(previewDigest == view.Digest && (action == "run") == (view.Attempt == null),
                    "Refresh the deployment preview before dispatch.");
                transport?.Guard(policy, request, action);
                var state = coordinator.Execute(policy, request, action, previewDigest);
                // CI has its own durable deadlines. Stop after a bounded review
                // window and let a subsequent explicit resume start a new watch.
                int reviews = 0;
                while (state.Status is "PR_PENDING" or "CI_PENDING")
                {
                    var next = Inspect();
                    Wire.Require(Wire.Hash(next.Attempt) == Wire.Hash(state), "Another worker advanced this attempt.");
                    var due = state.NextCiPollAt;
                    if (state.Status == "PR_PENDING")
                    {
                        if (++reviews > 60) break;
                        due = clock.GetUtcNow().AddMinutes(1);
                    }
                    if (due == null) break;
                    progress?.Report(next.Attempt!);
                    var delay = due.Value - clock.GetUtcNow();
                    if (delay > TimeSpan.Zero) await Task.Delay(delay, clock, stop).ConfigureAwait(false);
                    stop.ThrowIfCancellationRequested();
                    transport?.Guard(policy, request, "resume");
                    state = coordinator.Execute(policy, request, "resume", next.Digest);
                }
                progress?.Report(state);
                return state;
            }, stop).ConfigureAwait(false);
        }
        finally { lock (sync) running = false; }
    }

    public void Dispose()
    {
        lock (sync)
        {
            if (disposed) return;
            Wire.Require(!running, "Stop and await the worker before disposing it.");
            disposed = true;
            transport?.Dispose();
        }
    }
}
