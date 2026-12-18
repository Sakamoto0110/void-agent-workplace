using System.Text.Json;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

// Repository coordinates are admitted by the installation. A candidate cannot supply
// a URL, select another App installation or override the trusted origin.
internal sealed record HostedRepository(long Id, string Owner, string Name)
{
    public string FullName => Owner + "/" + Name;

    internal void Validate()
    {
        Wire.Require(Id > 0 && Regex.IsMatch(Owner, @"\A[A-Za-z0-9][A-Za-z0-9-]{0,38}\z") &&
            Regex.IsMatch(Name, @"\A[A-Za-z0-9_.-]{1,100}\z") && Name is not ("." or ".."),
            "Invalid GitHub repository binding.");
    }
}

internal interface IGitHubApi
{
    JsonElement Send(HostedRepository repository, HttpMethod method, string path, object? body = null,
        CancellationToken cancellationToken = default, bool allowMissing = false);
    JsonElement Upload(HostedRepository repository, long releaseId, string name, Stream content,
        CancellationToken cancellationToken = default);
    JsonElement SendWithIntent(HostedRepository repository, HttpMethod method, string path,
        object? body, Action beforeWrite, CancellationToken cancellationToken = default)
    {
        beforeWrite();
        return Send(repository, method, path, body, cancellationToken);
    }
    JsonElement UploadWithIntent(HostedRepository repository, long releaseId, string name, Stream content,
        Action beforeWrite, CancellationToken cancellationToken = default)
    {
        beforeWrite();
        return Upload(repository, releaseId, name, content, cancellationToken);
    }
    byte[] AdvertiseRefs(HostedRepository repository, CancellationToken cancellationToken = default)
        => throw new NotSupportedException("Git transport unavailable.");
    byte[] ReceivePack(HostedRepository repository, byte[] request, CancellationToken cancellationToken = default)
        => throw new NotSupportedException("Git transport unavailable.");
    byte[] DownloadArtifact(HostedRepository repository, long artifactId, long expectedLength,
        CancellationToken cancellationToken = default)
        => throw new NotSupportedException("Actions artifact download unavailable.");
}

internal interface IHostedRepository : IRepository
{
    Pull EnsurePull(GitPlan plan);
    Pull? InspectPull(GitPlan plan);
    void CloseUnmerged(GitPlan plan, Pull? expected);
    GitPlan ConfirmIntegration(GitPlan prepared, string observedSha);
}

internal interface IGitHubReleases
{
    void VerifyRecovered(Target member, Package package, Release? previous, bool ticketRequired);
    Release? CurrentRelease(Target member);
    Release? FindRelease(Target member, string version);
    Release Prepare(Target member, Package package);
    Release VerifyPrepared(Target member, Package package);
    void Publish(Target member, Package package);
    void RestoreRelease(Target member, Package package, Release? previous);
}

// The publisher implements these steps in addition to IEffects. The coordinator
// prepares and verifies the entire graph before making the first asset public.
internal interface IStagedDelivery
{
    void VerifyRecovered(Target member, Package package, Release? previous, bool ticketRequired);
    Release Prepare(Target member, Package package);
    Release VerifyPrepared(Target member, Package package);
}
