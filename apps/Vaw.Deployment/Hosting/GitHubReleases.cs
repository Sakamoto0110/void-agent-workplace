using System.Globalization;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

// One instance per bound member. Requires an existing, verified stable channel
// (releases/latest and v<version> tags), including asset digests and a prior snapshot.
// The coordinator holds its durable writer lease.
// The local receipt is written BEFORE each ambiguous remote effect. A crash can
// require operator reconciliation but must never cause a duplicate publication.
internal sealed class GitHubReleases(IGitHubApi api, HostedRepository repo, Store store, Request request,
    Package prior, long botUserId, INuGetPromotion? nuget = null, string? releaseNotes = null) : IGitHubReleases
{
    sealed record Ticket(string Binding, string Nonce, Package Product, Release Previous, string? NuGetBinding,
        long? ReleaseId = null, string? Uploading = null, string Step = "draft")
    {
        [System.Text.Json.Serialization.JsonIgnore]
        public string Marker => $"<!-- vaw-release-{Nonce} -->";

        [System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
        public string? NotesSha256 { get; init; }
    }

    static string? NotesDigest(string? text)
    {
        if (text == null) return null;
        Wire.Require(text.Length <= 32000 && !string.IsNullOrWhiteSpace(text) &&
            !text.Contains("<!-- vaw-release-", StringComparison.OrdinalIgnoreCase) &&
            !text.Any(c => char.IsControl(c) && c is not ('\n' or '\t')),
            "Use approved LF release notes without reserved ownership markers.");
        return Wire.Sha(new System.Text.UTF8Encoding(false, true).GetBytes(text));
    }

    // Keep the ticket path stable. A changed note must not start another draft.
    readonly string? notesDigest = NotesDigest(releaseNotes);
    string Body(Ticket ticket) => releaseNotes == null ? ticket.Marker : releaseNotes + "\n\n" + ticket.Marker;

    readonly string binding = Wire.Hash(new { Repository = repo.Id, repo.FullName, botUserId, Request = Wire.Hash(request), prior.Id });
    string Receipt => $"Recovery/deployment/releases/{binding}.json";

    static string Tag(string version)
    {
        Wire.Require(Regex.IsMatch(version, @"\A[0-9]+(\.[0-9]+){1,3}(\+[a-zA-Z0-9.-]+)?\z") &&
            !version.Contains("..") && !version.EndsWith('.') && !version.EndsWith(".lock", StringComparison.Ordinal),
            "A stable release version is required for the latest channel.");
        return "v" + version;
    }

    Ticket? Load(Target member, Package? package = null)
    {
        repo.Validate();
        Wire.Require(botUserId > 0 && member.Id == prior.Id && request.Sources.Count(s => s.Id == member.Id) == 1,
            "Release member binding changed.");
        var expected = request.Sources.Single(s => s.Id == member.Id);
        if (member.RetainRelease != null)
            Wire.Require(package == null && nuget == null && !store.Exists(Receipt),
                "A retained release is read-only and cannot own a publication receipt.");
        if (package != null)
            Wire.Require(package.Id == member.Id && package.Version == expected.Version &&
                Wire.Commit(package.Commit) && package.Version != prior.Version, "Unbound release candidate.");
        if (!store.Exists(Receipt)) return null;
        var t = store.Read<Ticket>(Receipt);
        Wire.Require(t.Binding == binding && t.NuGetBinding == nuget?.Binding && t.NotesSha256 == notesDigest &&
            Wire.Digest(t.Nonce) && t.Product.Id == member.Id &&
            t.Product.Version == expected.Version && (package == null || Wire.Hash(t.Product) == Wire.Hash(package)),
            "Release receipt belongs to another attempt or package.");
        return t;
    }

    Ticket Save(Ticket t)
    {
        store.Put(Receipt, t, true);
        return t;
    }

    static JsonElement Field(JsonElement row, string name)
    {
        if (row.ValueKind == JsonValueKind.Object && row.TryGetProperty(name, out var value)) return value;
        throw new InvalidDataException("Missing GitHub release field " + name);
    }

    static string Text(JsonElement row, string name) => Field(row, name).GetString()
        ?? throw new InvalidDataException("Empty GitHub release field " + name);

    static long Id(JsonElement row)
    {
        var n = Field(row, "id");
        if (!n.TryGetInt64(out var id) || id <= 0) throw new InvalidDataException("Invalid GitHub release ID.");
        return id;
    }

    JsonElement Get(string path, bool optional = false)
        => api.Send(repo, HttpMethod.Get, path, allowMissing: optional);

    IEnumerable<JsonElement> Pages(string path)
    {
        for (int page = 1; page <= 100; page++)
        {
            var rows = Get($"{path}?per_page=100&page={page}");
            foreach (var row in rows.EnumerateArray()) yield return row;
            if (rows.GetArrayLength() < 100) yield break;
        }
        throw new Uncertain("GitHub release inventory exceeds the inspection limit.");
    }

    // The public by-tag endpoint cannot be used to find a draft after losing a POST response.
    JsonElement ByTag(string tag)
    {
        var matches = Pages("releases").Where(r => Text(r, "tag_name") == tag).Take(2).ToArray();
        Wire.Require(matches.Length <= 1, "Ambiguous release ownership for " + tag);
        return matches.FirstOrDefault();
    }

    // target_commitish may be a branch name. The actual ref is authoritative.
    string? TagTarget(string tag)
    {
        var reference = Get("git/ref/tags/" + Uri.EscapeDataString(tag), true);
        if (reference.ValueKind == JsonValueKind.Undefined) return null;
        Wire.Require(Text(reference, "ref") == "refs/tags/" + tag, "Unexpected tag reference.");
        var obj = Field(reference, "object");
        for (int depth = 0; depth < 8; depth++)
        {
            string sha = Text(obj, "sha");
            Wire.Require(Wire.Commit(sha), "Malformed tag target.");
            if (Text(obj, "type") == "commit") return sha;
            Wire.Require(Text(obj, "type") == "tag", "Tag does not identify a commit.");
            var annotated = Get("git/tags/" + sha);
            Wire.Require(Text(annotated, "sha") == sha, "Annotated tag changed.");
            obj = Field(annotated, "object");
        }
        throw new Uncertain("Cannot resolve nested tag.");
    }

    static Dictionary<string, FilePin> Pins(Package package)
    {
        var pins = package.Builds.SelectMany(b => b.Artifacts).ToArray();
        var names = Wire.Unique(pins.Select(a => Path.GetFileName(a.Path)), "release asset");
        Wire.Require(names.All(n => Regex.IsMatch(n, @"\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,254}\z") && !n.EndsWith('.')) &&
            pins.All(a => Wire.Digest(a.Sha256) && a.Length > 0), "Invalid release asset identity.");
        return pins.ToDictionary(a => Path.GetFileName(a.Path), StringComparer.Ordinal);
    }

    Release Inspect(JsonElement row, Package package, Ticket? ticket, bool partial = false)
    {
        long id = Id(row);
        var draft = Field(row, "draft").GetBoolean();
        var tag = Tag(package.Version);
        Wire.Require(Text(row, "tag_name") == tag && !Field(row, "prerelease").GetBoolean(),
            "Unexpected release tag or channel.");
        if (ticket != null)
        {
            Wire.Require(ticket.ReleaseId == id && Id(Field(row, "author")) == botUserId && Text(row, "body") == Body(ticket) &&
                Text(row, "target_commitish") == package.Commit, "Hosted release ownership changed.");
            if (!draft) Wire.Require(ticket.Step is "publishing" or "published" or "withdrawing",
                "Unapproved publication detected.");
        }
        var target = TagTarget(tag);
        if (draft)
            Wire.Require(ticket != null && (target == null ||
                (ticket.Step is "withdrawing" or "retired" && target == package.Commit)), "Unexpected draft tag.");
        else
            Wire.Require(target == package.Commit, "Published tag does not resolve to the qualified commit.");

        var pins = Pins(package);
        var assets = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var asset in Pages($"releases/{id}/assets").OrderBy(a => Text(a, "name"), StringComparer.Ordinal))
        {
            var name = Text(asset, "name");
            Wire.Require((ticket == null || Id(Field(asset, "uploader")) == botUserId) &&
                pins.TryGetValue(name, out var pin) && Text(asset, "state") == "uploaded" &&
                Field(asset, "size").TryGetInt64(out var length) && length == pin.Length &&
                Text(asset, "digest") == "sha256:" + pin.Sha256 && assets.TryAdd(name, pin.Sha256),
                "Unverified, additional or duplicate GitHub release asset.");
        }
        Wire.Require(partial && draft || assets.Count == pins.Count, "Incomplete GitHub release assets.");
        return new Release(id.ToString(CultureInfo.InvariantCulture), package.Version, tag, package.Commit,
            package.Digest, assets, draft ? "draft" : "published");
    }

    JsonElement Latest()
    {
        var latest = Get("releases/latest", true);
        Wire.Require(latest.ValueKind != JsonValueKind.Undefined,
            "Missing stable release. This deployment cannot bootstrap a publication channel.");
        return latest;
    }

    Release Prior()
    {
        var release = Inspect(Latest(), prior, null);
        Wire.Require(release.Visibility == "published", "Prior release unavailable.");
        return release;
    }

    void RequirePrevious(Release previous) =>
        Wire.Require(Wire.Hash(Prior()) == Wire.Hash(previous), "The prior release changed externally.");

    public Release? CurrentRelease(Target member)
    {
        var ticket = Load(member);
        var row = Latest();
        if (ticket == null || Id(row) != ticket.ReleaseId) return Inspect(row, prior, null);
        var release = Inspect(row, ticket.Product, ticket);
        Wire.Require(release.Visibility == "published", "Draft cannot be the current release.");
        nuget?.VerifyPublished(ticket.Product);
        return release;
    }

    public Release? FindRelease(Target member, string version)
    {
        var ticket = Load(member);
        if (ticket == null || ticket.Product.Version != version)
        {
            var tag = Tag(version);
            Wire.Require(ByTag(tag).ValueKind == JsonValueKind.Undefined && TagTarget(tag) == null,
                "Release version or tag is already in use.");
            return null;
        }
        var release = VerifyPrepared(member, ticket.Product);
        if (release.Visibility == "published") nuget?.VerifyPublished(ticket.Product);
        return release;
    }

    Ticket Bind(Ticket ticket, JsonElement row)
    {
        if (row.ValueKind == JsonValueKind.Undefined)
            throw new Uncertain("Draft creation unconfirmed. Refusing duplicate POST.");
        ticket = ticket with { ReleaseId = Id(row) };
        Inspect(row, ticket.Product, ticket, true);
        return Save(ticket);
    }

    JsonElement Owned(Ticket t) => t.ReleaseId is { } id
        ? Get($"releases/{id}") : throw new Uncertain("Missing draft identity.");

    public Release Prepare(Target member, Package package)
    {
        var ticket = Load(member, package);
        var pins = Pins(package);
        foreach (var pin in pins.Values) store.Check(pin);
        nuget?.Prepare(package);
        if (ticket == null)
        {
            var previous = Prior();
            FindRelease(member, package.Version);
            var nonce = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
            ticket = new Ticket(binding, nonce, package, previous, nuget?.Binding) { NotesSha256 = notesDigest };
            var row = api.SendWithIntent(repo, HttpMethod.Post, "releases", new
            {
                tag_name = Tag(package.Version), target_commitish = package.Commit,
                name = Tag(package.Version), body = Body(ticket), draft = true, prerelease = false
            }, () => Save(ticket));
            ticket = Bind(ticket, row);
        }
        else if (ticket.ReleaseId == null) ticket = Bind(ticket, ByTag(Tag(package.Version)));

        if (ticket.Step != "draft") return VerifyPrepared(member, package);
        RequirePrevious(ticket.Previous);
        var staged = Inspect(Owned(ticket), package, ticket, true);
        if (ticket.Uploading != null)
        {
            if (!staged.Assets.ContainsKey(ticket.Uploading))
                throw new Uncertain("Asset upload unconfirmed. Inspect the draft before resuming.");
            ticket = Save(ticket with { Uploading = null });
        }
        foreach (var (name, pin) in pins)
        {
            if (staged.Assets.ContainsKey(name)) continue;
            using var stream = PromotionFile.Open(store, pin);
            ticket = ticket with { Uploading = name };
            api.UploadWithIntent(repo, ticket.ReleaseId!.Value, name, stream, () => Save(ticket));
            staged = Inspect(Owned(ticket), package, ticket, true);
            if (!staged.Assets.ContainsKey(name)) throw new Uncertain("Uploaded asset not observable.");
            ticket = Save(ticket with { Uploading = null });
        }
        return VerifyPrepared(member, package);
    }

    public Release VerifyPrepared(Target member, Package package)
    {
        var t = Load(member, package) ?? throw new Uncertain("No release preparation receipt.");
        Wire.Require(t.Step is "draft" or "publishing" or "published" && t.Uploading == null, "Incomplete or retired draft.");
        foreach (var pin in Pins(package).Values) store.Check(pin);
        var release = Inspect(Owned(t), package, t);
        if (release.Visibility == "draft")
        {
            if (t.Step != "draft") throw new Uncertain("Unconfirmed publication. Inspect the remote release.");
            RequirePrevious(t.Previous);
            nuget?.Prepare(package);
        }
        return release;
    }

    public void Publish(Target member, Package package)
    {
        var staged = VerifyPrepared(member, package);
        var t = Load(member, package)!;
        if (staged.Visibility == "draft")
        {
            t = t with { Step = "publishing" };
            api.SendWithIntent(repo, HttpMethod.Patch, $"releases/{t.ReleaseId}",
                new { draft = false, make_latest = "true" }, () => Save(t));
        }
        var published = Inspect(Owned(t), package, t);
        Wire.Require(published.Visibility == "published" &&
            Wire.Hash(Inspect(Get("releases/latest"), package, t)) == Wire.Hash(published),
            "GitHub publication is not confirmed as latest.");
        Save(t with { Step = "published" });
        nuget?.Promote(package);
        nuget?.VerifyPublished(package);
    }

    public void RestoreRelease(Target member, Package package, Release? previous)
    {
        var t = Load(member, package);
        if (previous == null) throw new Uncertain("Missing previous release proof.");
        if (t == null) { VerifyRecovered(member, package, previous, false); return; }
        Wire.Require(Wire.Hash(t.Previous) == Wire.Hash(previous), "Recovery release identity changed.");
        nuget?.RequireReversible(package);
        if (t.ReleaseId == null) t = Bind(t, ByTag(Tag(package.Version)));
        var row = Owned(t);
        var release = Inspect(row, package, t, true);
        if (release.Visibility == "published")
        {
            if (Field(row, "immutable").GetBoolean())
                throw new Uncertain("Immutable public release requires an approved corrective version.");
            if (t.Step == "withdrawing") throw new Uncertain("Unconfirmed withdrawal. Inspect remote state.");
            Wire.Require(Wire.Hash(Inspect(Get("releases/latest"), package, t)) == Wire.Hash(release),
                "Another release superseded this attempt.");
            t = t with { Step = "withdrawing" };
            api.SendWithIntent(repo, HttpMethod.Patch, $"releases/{t.ReleaseId}", new { draft = true }, () => Save(t));
            release = Inspect(Owned(t), package, t, true);
        }
        if (release.Visibility != "draft" || t.Step is "publishing" or "published")
            throw new Uncertain("Release withdrawal not proven.");
        RequirePrevious(previous);
        if (TagTarget(release.Tag) != null)
            throw new Uncertain("Release withdrawn but tag remains visible. Review the residual tag before recovery.");
        Save(t with { Step = "retired" });
    }

    // A previous release being latest cannot prove the absence of a second public
    // version, an exposed tag or a distribution to an independent package feed.
    // This check is read-only and must run again before reopening consumption.
    public void VerifyRecovered(Target member, Package package, Release? previous, bool ticketRequired)
    {
        var t = Load(member, package);
        if (previous == null) throw new Uncertain("Missing previous release proof.");
        if (ticketRequired && t == null) throw new Uncertain("The release recovery receipt disappeared.");
        nuget?.RequireReversible(package);
        var tag = Tag(package.Version);
        var byTag = ByTag(tag);
        if (t == null)
        {
            if (byTag.ValueKind != JsonValueKind.Undefined)
                throw new Uncertain("Release or draft found without a corresponding local receipt.");
        }
        else
        {
            if (t.Step != "retired" || t.ReleaseId == null || Wire.Hash(t.Previous) != Wire.Hash(previous))
                throw new Uncertain("Unconfirmed release retirement.");
            if (byTag.ValueKind == JsonValueKind.Undefined || Id(byTag) != t.ReleaseId ||
                !Field(byTag, "draft").GetBoolean() || Inspect(Owned(t), package, t, true).Visibility != "draft")
                throw new Uncertain("The retained release draft changed after withdrawal.");
        }
        if (TagTarget(tag) != null)
            throw new Uncertain("A release tag is still visible after recovery.");
        RequirePrevious(previous);
    }
}

internal static class PromotionFile
{
    // Hash the same locked file handle that supplies the payload.
    public static FileStream Open(Store store, FilePin pin)
    {
        var stream = new FileStream(store.Resolve(pin.Path), FileMode.Open, FileAccess.Read, FileShare.Read);
        try
        {
            Wire.Require(stream.Length == pin.Length &&
                Convert.ToHexStringLower(SHA256.HashData(stream)) == pin.Sha256, "Approved release bytes changed.");
            stream.Position = 0;
            return stream;
        }
        catch { stream.Dispose(); throw; }
    }
}
