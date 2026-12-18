using System.IO.Compression;
using System.Text.RegularExpressions;
using System.Xml;
using System.Xml.Linq;

namespace Vaw.Deployment;

internal interface INuGetPromotion
{
    string Binding { get; }
    void Prepare(Package package);
    void Promote(Package package);
    void VerifyPublished(Package package);
    void RequireReversible(Package package);
}

// A trusted installation supplies this binding only for a qualified registry.
// A signing registry must prove the original payload's digest through verified
// provenance. A matching version, upload result or post-signing hash is insufficient.
public interface INuGetFeed
{
    string Identity { get; }
    string? OriginalSha256(string id, string version);
    void Push(string id, string version, Stream payload);
}

// Opt in by pinning the full NuGet package set separately from release assets.
// Symbol archives remain GitHub assets. No API key or feed URL comes from a build.
internal sealed class NuGetPromotion(Store store, Request request, string member, INuGetFeed feed,
    IReadOnlyDictionary<string, string> coordinates, Action? authorize = null) : INuGetPromotion
{
    sealed record Artifact(string Id, string Version, FilePin Pin);
    readonly string identity = feed.Identity;
    readonly Dictionary<string, string> allowed = new(coordinates, StringComparer.Ordinal);
    public string Binding => Wire.Hash(new { identity, member, Packages = allowed.OrderBy(p => p.Key, StringComparer.Ordinal).ToArray() });

    string Intent(Artifact a) => $"Recovery/deployment/nuget/{Wire.Hash(new
        { identity, member, Request = Wire.Hash(request), a.Id, a.Version })}.json";

    Artifact[] Packages(Package package)
    {
        Wire.Require(member == package.Id && request.Sources.Any(s => s.Id == member && s.Version == package.Version) &&
            !string.IsNullOrWhiteSpace(identity) && identity == feed.Identity, "NuGet authority changed.");
        var items = new List<Artifact>();
        foreach (var pin in package.Builds.SelectMany(b => b.Artifacts)
            .Where(f => f.Path.EndsWith(".nupkg", StringComparison.OrdinalIgnoreCase)))
        {
            using var file = PromotionFile.Open(store, pin);
            using var archive = new ZipArchive(file, ZipArchiveMode.Read);
            var spec = archive.Entries.Single(e => e.Name == e.FullName &&
                e.Name.EndsWith(".nuspec", StringComparison.OrdinalIgnoreCase));
            Wire.Require(spec.Length is > 0 and <= 1048576, "Invalid NuGet manifest size.");
            using var input = spec.Open();
            using var reader = XmlReader.Create(input, new XmlReaderSettings
            {
                DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = 1048576
            });
            XElement root;
            try { root = XElement.Load(reader); }
            catch (XmlException) { throw new InvalidDataException("Invalid NuGet package manifest."); }
            var ns = root.Name.Namespace;
            var data = root.Elements(ns + "metadata").Single();
            var id = data.Elements(ns + "id").Single().Value;
            var version = data.Elements(ns + "version").Single().Value;
            Wire.Require(root.Name == ns + "package" && Regex.IsMatch(id, @"\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}\z") &&
                allowed.TryGetValue(id, out var bound) && version == bound &&
                Regex.IsMatch(version, @"\A[0-9]+(\.[0-9]+){1,3}(-[a-zA-Z0-9.-]+)?\z"), "NuGet coordinates differ.");
            items.Add(new Artifact(id, version, pin));
        }
        Wire.Require(Wire.Same(Wire.Unique(items.Select(a => a.Id), "NuGet package"), allowed.Keys),
            "NuGet package set is incomplete.");
        return items.ToArray();
    }

    bool Confirmed(Artifact a)
    {
        var observed = feed.OriginalSha256(a.Id, a.Version);
        if (!store.Exists(Intent(a)))
        {
            Wire.Require(observed == null, "NuGet version already in use. Refusing duplicate upload.");
            return false;
        }
        Wire.Require(Wire.Hash(store.Read<Artifact>(Intent(a))) == Wire.Hash(a), "NuGet intent mismatch.");
        if (observed == null) throw new Uncertain("NuGet upload unconfirmed. Refusing duplicate upload.");
        Wire.Require(observed == a.Pin.Sha256, "NuGet provenance does not match approved bytes.");
        return true;
    }

    public void Prepare(Package package)
    {
        foreach (var a in Packages(package)) Confirmed(a);
    }

    public void Promote(Package package)
    {
        var items = Packages(package);
        foreach (var a in items) Confirmed(a);
        foreach (var a in items)
        {
            if (Confirmed(a)) continue;
            using var payload = PromotionFile.Open(store, a.Pin);
            authorize?.Invoke();
            store.Put(Intent(a), a);
            authorize?.Invoke();
            Wire.Require(feed.Identity == identity, "NuGet authority changed.");
            feed.Push(a.Id, a.Version, payload);
            Wire.Require(Confirmed(a), "NuGet upload unverified.");
        }
    }

    public void VerifyPublished(Package package)
    {
        foreach (var a in Packages(package)) Wire.Require(Confirmed(a), "Missing NuGet promotion.");
    }

    public void RequireReversible(Package package)
    {
        // Check both the immutable request history and the destination. Lost local
        // evidence or an upload by another actor cannot establish a clean rollback.
        if (Packages(package).Any(a => store.Exists(Intent(a)) || feed.OriginalSha256(a.Id, a.Version) != null))
            throw new Uncertain("NuGet publication may be irreversible. Verify registry state and arrange a corrective release.");
    }
}
