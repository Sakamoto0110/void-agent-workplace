using System.IO.Compression;
using System.Text.Json;
using Vaw.Deployment;

namespace HostedTests;

internal static class ReleaseTests
{
    static readonly HostedRepository Repo = new(18, "example", "assets");
    static readonly Target Member = new("assets", "assets", "candidate", "remote", "main", "merge",
        "assets", [], [], ["host"], ["Release"], ["tests"], "offline fixture");
    static readonly string Old = new('a', 40), New = new('b', 40);
    static readonly Request Request = new("hosted", 1, Wire.Hash(Repo), 1, Wire.Hash("prior"),
        [new(Member.Id, New, Old, "2.0.0", "topic")]);

    sealed class Registry : INuGetFeed
    {
        public string Identity => "fixture";
        public string? Digest;
        public int Pushes;
        public string? OriginalSha256(string id, string version) => Digest;
        public void Push(string id, string version, Stream payload)
        {
            Assert.That(id == "Lab.Assets" && version == "2.0.0", "Approved NuGet coordinates.");
            using var data = new MemoryStream();
            payload.CopyTo(data);
            Digest = Wire.Sha(data.ToArray());
            Pushes++;
            throw new Uncertain("Lost registry reply");
        }
    }

    sealed class Host : IGitHubApi
    {
        public bool Exists, Published, Immutable, Corrupt, Extra, MissingPrior, NonLatest;
        public string? Tag, Lost;
        public string Body = "";
        public int Created, Uploaded, Promoted, Withdrawn;
        public long Actor = 42;
        public byte[]? Bytes;
        public string Asset = "candidate.bin";

        JsonElement Row(bool prior) => JsonSerializer.SerializeToElement(new
        {
            id = prior ? 10 : 20, draft = !prior && !Published, prerelease = false, immutable = Immutable,
            author = new { id = prior ? 28 : Actor },
            tag_name = prior ? "v1.0.0" : "v2.0.0", target_commitish = prior ? "main" : New, body = prior ? "" : Body
        });

        void Acknowledge(string operation)
        {
            if (operation != Lost) return;
            Lost = null;
            throw new Uncertain("Lost " + operation + " reply");
        }

        public JsonElement Send(HostedRepository repository, HttpMethod method, string path, object? body = null,
            CancellationToken cancellationToken = default, bool allowMissing = false)
        {
            if (repository != Repo) throw new Exception("Cross-repository request");
            if (method == HttpMethod.Post && path == "releases")
            {
                var input = JsonSerializer.SerializeToElement(body);
                Assert.That(!Exists && input.GetProperty("tag_name").GetString() == "v2.0.0" &&
                    input.GetProperty("target_commitish").GetString() == New && input.GetProperty("draft").GetBoolean(),
                    "Only create a private draft against the approved commit.");
                Body = input.GetProperty("body").GetString()!;
                Exists = true;
                Created++;
                Acknowledge("draft");
                return Row(false);
            }
            if (method == HttpMethod.Patch && path == "releases/20")
            {
                var patch = JsonSerializer.SerializeToElement(body);
                Published = !patch.GetProperty("draft").GetBoolean();
                if (Published)
                {
                    Assert.That(patch.GetProperty("make_latest").GetString() == "true" && Bytes != null, "Promote a complete draft.");
                    Tag = New;
                    Promoted++;
                    Acknowledge("promote");
                }
                else Withdrawn++;
                return Row(false);
            }
            if (method != HttpMethod.Get) throw new Exception("Unexpected release mutation " + path);
            if (path == "releases/latest") return MissingPrior && allowMissing ? default : Row(!Published || NonLatest);
            if (path == "releases/20" && Exists) return Row(false);
            if (path == "releases?per_page=100&page=1")
                return JsonSerializer.SerializeToElement(Exists ? new[] { Row(true), Row(false) } : new[] { Row(true) });
            if (path is "git/ref/tags/v1.0.0" or "git/ref/tags/v2.0.0")
            {
                bool prior = path.EndsWith("v1.0.0", StringComparison.Ordinal);
                if (!prior && Tag == null && allowMissing) return default;
                return JsonSerializer.SerializeToElement(new
                {
                    @ref = prior ? "refs/tags/v1.0.0" : "refs/tags/v2.0.0",
                    @object = new { type = "commit", sha = prior ? Old : Tag }
                });
            }
            if (path is "releases/10/assets?per_page=100&page=1" or "releases/20/assets?per_page=100&page=1")
            {
                bool prior = path.StartsWith("releases/10/", StringComparison.Ordinal);
                byte[]? data = prior ? "stable"u8.ToArray() : Bytes;
                if (data == null) return JsonSerializer.SerializeToElement(Array.Empty<object>());
                var hash = !prior && Corrupt ? Wire.Hash("tamper") : Wire.Sha(data);
                var item = new { name = prior ? "stable.bin" : Asset, size = data.Length,
                    state = "uploaded", uploader = new { id = prior ? 28 : Actor }, digest = "sha256:" + hash };
                return JsonSerializer.SerializeToElement(!prior && Extra ? new[] { item, item } : new[] { item });
            }
            throw new Exception("Unexpected GitHub read " + path);
        }

        public JsonElement Upload(HostedRepository repository, long releaseId, string name, Stream content,
            CancellationToken cancellationToken = default)
        {
            Assert.That(repository == Repo && releaseId == 20 && Exists && !Published && Bytes == null &&
                content.CanSeek && content.Position == 0, "Asset ownership and upload identity.");
            Asset = name;
            using var buffer = new MemoryStream();
            content.CopyTo(buffer);
            Bytes = buffer.ToArray();
            Uploaded++;
            Acknowledge("upload");
            return default;
        }
    }

    sealed class Runbook
    {
        readonly Store store = new(Assert.Scratch("release"));
        public readonly Host Api = new();
        public readonly Package Candidate;
        public readonly Release Prior;
        readonly Package baseline;
        readonly INuGetPromotion? nuget;

        public Runbook(Registry? registry = null, Action? authorize = null)
        {
            Package Pack(string version, string sha, string name, byte[] data)
            {
                store.PutBytes(name, data);
                return new Package("assets", version, sha, Old, [new BuildProof("assets", sha, Old,
                    "lab", "host", "Release", ["tests"], store.Pin(name), [store.Pin(name)], new())]);
            }
            baseline = Pack("1.0.0", Old, "stable.bin", "stable"u8.ToArray());
            if (registry == null)
                Candidate = Pack("2.0.0", New, "candidate.bin", "candidate"u8.ToArray());
            else
            {
                using var data = new MemoryStream();
                using (var zip = new ZipArchive(data, ZipArchiveMode.Create, true))
                using (var writer = new StreamWriter(zip.CreateEntry("Lab.Assets.nuspec").Open()))
                    writer.Write("<package><metadata><id>Lab.Assets</id><version>2.0.0</version></metadata></package>");
                Candidate = Pack("2.0.0", New, "Lab.Assets.2.0.0.nupkg", data.ToArray());
                nuget = new NuGetPromotion(store, Request, "assets", registry,
                    new Dictionary<string,string> { ["Lab.Assets"] = "2.0.0" }, authorize);
            }
            Prior = Open().CurrentRelease(Member)!;
        }
        public GitHubReleases Open(string? notes = null) => new(Api, Repo, store, Request, baseline, 42, nuget, notes);
        public GitHubReleases WithoutTicket() => new(Api, Repo, new Store(Assert.Scratch("missing-ticket")),
            Request, baseline, 42, nuget);
        public Release Stage() => Open().Prepare(Member, Candidate);
        public void Promote() => Open().Publish(Member, Candidate);
        public void Recover() => Open().RestoreRelease(Member, Candidate, Prior);
        public void Verify() => Open().VerifyRecovered(Member, Candidate, Prior, true);
    }

    public static void Run()
    {
        var annotated = new Runbook();
        const string notes = "## Highlights\n\n- Improved rendering on Windows.";
        Assert.Reject<InvalidDataException>(() => annotated.Open("<!-- vaw-release-invalid -->"));
        Assert.Reject<InvalidDataException>(() => annotated.Open("Headline\r\n"));
        Assert.Reject<InvalidDataException>(() => annotated.Open(new string('x', 32001)));
        annotated.Open(notes).Prepare(Member, annotated.Candidate);
        string approvedBody = annotated.Api.Body;
        Assert.That(approvedBody.StartsWith(notes + "\n\n<!-- vaw-release-", StringComparison.Ordinal),
            "Draft lacks the reviewed notes or ownership marker.");
        Assert.Reject<InvalidDataException>(() => annotated.Open(notes + "!").Prepare(Member, annotated.Candidate));
        Assert.Reject<InvalidDataException>(annotated.Promote);
        annotated.Api.Body = approvedBody.Replace("Windows", "Linux");
        Assert.Reject<InvalidDataException>(() => annotated.Open(notes).Publish(Member, annotated.Candidate));
        Assert.That(annotated.Api.Created == 1 && annotated.Api.Promoted == 0, "Changed notes allowed a write.");
        annotated.Api.Body = approvedBody;
        annotated.Open(notes).Publish(Member, annotated.Candidate);
        Assert.That(annotated.Open(notes).CurrentRelease(Member)?.Visibility == "published", "Lost notes after restart.");

        // Restart with fresh providers after each lost reply.
        var run = new Runbook();
        run.Recover();
        run.Open().VerifyRecovered(Member, run.Candidate, run.Prior, false);
        Assert.Reject<Uncertain>(run.Verify);
        run.Api.Tag = New;
        Assert.Reject<Uncertain>(run.Recover);
        run.Api.Tag = null;
        run.Api.Lost = "draft";
        Assert.Reject<Uncertain>(() => run.Stage());
        run.Api.Lost = "upload";
        Assert.Reject<Uncertain>(() => run.Stage());
        var staged = run.Stage();
        Assert.Reject<Uncertain>(run.Verify);
        Assert.Reject<Uncertain>(() => run.WithoutTicket().RestoreRelease(Member, run.Candidate, run.Prior));
        Assert.That(staged.Visibility == "draft" && staged.Id == "20" && staged.Target == New &&
            run.Api.Created == 1 && run.Api.Uploaded == 1 && run.Api.Promoted == 0, "Reconciled draft without replay.");
        run.Api.Corrupt = true;
        Assert.Reject<InvalidDataException>(run.Promote);
        run.Api.Corrupt = false;
        run.Api.Extra = true;
        Assert.Reject<InvalidDataException>(run.Promote);
        run.Api.Extra = false;
        run.Api.Lost = "promote";
        Assert.Reject<Uncertain>(run.Promote);
        run.Promote();
        var receipt = run.Open().FindRelease(Member, "2.0.0");
        Assert.That(run.Api.Promoted == 1 && Wire.Hash(receipt) == Wire.Hash(staged with { Visibility = "published" }),
            "Verified exact bytes and stable release identity after lost promotion.");
        run.Api.Tag = Old;
        Assert.Reject<InvalidDataException>(run.Recover);
        run.Api.Tag = New;
        run.Api.Immutable = true;
        Assert.Reject<Uncertain>(run.Recover);
        Assert.That(run.Api.Withdrawn == 0, "Do not change unrelated or immutable releases.");
        run.Api.Immutable = false;
        Assert.Reject<Uncertain>(run.Recover);
        Assert.That(run.Api.Withdrawn == 1 && run.Api.Tag == New, "Residual tag requires review.");
        run.Api.Tag = null;
        run.Recover();
        run.Recover();
        run.Verify();
        run.Api.Tag = New;
        Assert.Reject<Uncertain>(run.Verify);
        run.Api.Published = true;
        run.Api.NonLatest = true;
        Assert.Reject<Uncertain>(run.Verify);
        Assert.Reject<Uncertain>(() => run.WithoutTicket().VerifyRecovered(Member, run.Candidate, run.Prior, false));
        run.Api.Published = false;
        run.Api.Tag = null;
        run.Api.NonLatest = false;
        run.Verify();
        Assert.That(run.Api.Withdrawn == 1 && Wire.Hash(run.Open().CurrentRelease(Member)) == Wire.Hash(run.Prior),
            "Recovery never replays a withdrawal.");
        Assert.Reject<InvalidDataException>(run.Promote);

        var collision = new Runbook();
        collision.Api.MissingPrior = true;
        Assert.Reject<InvalidDataException>(() => collision.Open().CurrentRelease(Member));
        Assert.Reject<InvalidDataException>(() => collision.Stage());
        collision.Api.MissingPrior = false;
        Assert.Reject<InvalidDataException>(() => collision.Open().FindRelease(Member, "2.0.0-rc.1"));
        collision.Api.Exists = true;
        Assert.Reject<InvalidDataException>(() => collision.Stage());
        collision.Api.Exists = false;
        collision.Api.Tag = New;
        Assert.Reject<InvalidDataException>(() => collision.Stage());
        Assert.That(collision.Api.Created == 0, "Existing tag or draft prevents creation.");
        collision.Api.Tag = null;
        collision.Stage();
        collision.Api.Actor = 11;
        Assert.Reject<InvalidDataException>(collision.Promote);
        collision.Api.Actor = 42;
        collision.Api.Body = "different owner";
        Assert.Reject<InvalidDataException>(collision.Promote);
        Assert.Reject<InvalidDataException>(collision.Recover);

        var revokedFeed = new Registry();
        int grants = 0;
        var revoked = new Runbook(revokedFeed, () =>
        {
            if (++grants == 2) throw new UnauthorizedAccessException("Revoked after intent.");
        });
        revoked.Stage();
        Assert.Reject<UnauthorizedAccessException>(revoked.Promote);
        Assert.That(grants == 2 && revokedFeed.Pushes == 0, "Check authority immediately before immutable publication.");
        var registry = new Registry();
        var signed = new Runbook(registry);
        signed.Stage();
        Assert.That(registry.Pushes == 0, "Staging never publishes to a package feed.");
        Assert.Reject<Uncertain>(signed.Promote);
        signed.Promote();
        Assert.That(registry.Pushes == 1 && signed.Api.Promoted == 1, "Reconcile a lost immutable upload reply.");
        Assert.Reject<Uncertain>(signed.Recover);
        registry.Digest = Wire.Hash("other payload");
        Assert.Reject<InvalidDataException>(signed.Promote);
        var inactive = new Registry();
        var retired = new Runbook(inactive);
        retired.Stage();
        retired.Recover();
        retired.Verify();
        inactive.Digest = Wire.Hash("new public package");
        Assert.Reject<Uncertain>(retired.Verify);
        Assert.That(inactive.Pushes == 0, "Recovery rechecks the feed without pushing.");
        var duplicate = new Runbook(registry);
        Assert.Reject<InvalidDataException>(() => duplicate.Stage());
        Assert.That(duplicate.Api.Created == 0, "Do not ignore duplicate registry coordinates.");
    }
}
