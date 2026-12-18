using System.IO.Compression;
using System.Net;
using System.Text;
using System.Text.Json;
using Vaw.Deployment;

namespace HostedTests;

internal static class ArtifactTests
{
    static readonly HostedRepository Repo = new(15, "example", "demo");
    static readonly WorkflowArtifact Binding = new("example-bundle", "bundle.zip", "manifest.json", "release.json", "profile.json");
    static readonly string Head = new('c', 40);
    const string Version = "1.2.3";
    const long RunId = 42;

    static byte[] Zip(params (string Name, byte[] Bytes)[] entries)
    {
        using var stream = new MemoryStream();
        using (var zip = new ZipArchive(stream, ZipArchiveMode.Create, true))
            foreach (var (name, data) in entries)
            {
                var entry = zip.CreateEntry(name);
                entry.LastWriteTime = DateTimeOffset.UnixEpoch.AddYears(40);
                using var output = entry.Open();
                output.Write(data);
            }
        return stream.ToArray();
    }

    static byte[] Bundle(string commit, string version, string? bad = null)
    {
        byte[] file = "example payload"u8.ToArray();
        var sdkId = Wire.Sha(file);
        var build = Wire.Hash("public build");
        var profile = Wire.Bytes(new
        {
            profile = "shipping", configuration = "Release", distributionClass = "public",
            productVersion = version, sdkBuildId = bad == "profile-id" ? sdkId : build
        });
        var shipping = new { profile = "shipping", configuration = "Release", sdkBuildId = build,
            manifest = "profile.json", manifestSha256 = bad == "profile-hash" ? sdkId : Wire.Sha(profile) };
        var manifest = Wire.Bytes(new
        {
            schemaVersion = 1, productVersion = version, sdkId,
            distributionClass = bad == "private" ? "internal" : "public",
            profiles = Enumerable.Repeat(shipping, bad == "profiles" ? 2 : bad == "missing-profile" ? 0 : 1).ToArray(),
            files = new[] { new { path = "bin/sample", size = file.Length, sha256 = sdkId },
                new { path = "profile.json", size = profile.Length, sha256 = Wire.Sha(profile) } }
        });
        var inner = Zip(("manifest.json", manifest), ("profile.json", profile), (bad == "path" ? "../bin/sample" : "bin/sample",
            bad == "file" ? [0] : file));
        var receipt = Wire.Bytes(new
        {
            schemaVersion = 1, productVersion = version, sourceCommit = commit,
            shippingBuildId = bad == "shipping" ? sdkId : build,
            sdkCatalogSha256 = bad == "catalog" ? sdkId : Wire.Sha(manifest),
            sdkId = bad == "id" ? Wire.Sha(inner) : sdkId,
            archives = new[] { new { name = "bundle.zip", size = inner.Length, sha256 = bad == "hash" ? sdkId : Wire.Sha(inner) } }
        });
        if (bad == "json") receipt = Encoding.UTF8.GetBytes("{\"sourceCommit\":\"bad\"," + Encoding.UTF8.GetString(receipt)[1..]);
        if (bad == "duplicate") return Zip(("bundle.zip", inner), ("release.json", receipt), ("BUNDLE.zip", inner));
        return Zip(("bundle.zip", inner), ("release.json", receipt));
    }

    internal sealed class Server(HostedRepository repo, long runId, string commit, string version, string branch) : IGitHubApi
    {
        public long ArtifactId { get; set; } = 7;
        public byte[] Content { get; set; } = Bundle(commit, version);
        public string? Fault { get; set; }
        public int Downloads { get; private set; }

        public JsonElement Send(HostedRepository repository, HttpMethod method, string path, object? body = null,
            CancellationToken cancellationToken = default, bool allowMissing = false)
        {
            Assert.That(repository == repo && method == HttpMethod.Get && body == null, "Artifact requests must be scoped reads.");
            var item = new
            {
                id = ArtifactId, name = Binding.Name, size_in_bytes = Content.Length,
                digest = "sha256:" + (Fault == "digest" ? Wire.Sha([]) : Wire.Sha(Content)),
                expired = Fault == "expired", created_at = "2026-02-01T00:10:00Z",
                expires_at = Fault == "date" ? "2026-02-01T00:12:00Z" : "2099-01-01T00:00:00Z",
                workflow_run = new
                {
                    id = Fault == "run" ? runId + 1 : runId, repository_id = repo.Id,
                    head_repository_id = Fault == "fork" ? repo.Id + 1 : repo.Id,
                    head_sha = Fault == "source" ? new string('e', 40) : commit, head_branch = branch
                }
            };
            if (path == $"actions/runs/{runId}")
                return JsonSerializer.SerializeToElement(new
                {
                    id = runId, head_branch = branch, head_sha = commit, status = "completed",
                    conclusion = Fault == "conclusion" ? "failure" : "success",
                    repository = new { id = repo.Id }, head_repository = new { id = repo.Id },
                    run_started_at = Fault == "old" ? "2026-02-01T00:15:00Z" : "2026-02-01T00:00:00Z"
                });
            if (path == $"actions/runs/{runId}/artifacts?per_page=100&page=1")
                return JsonSerializer.SerializeToElement(new
                {
                    total_count = Fault is "many" or "incomplete" ? 2 : 1,
                    artifacts = Fault == "many" ? new[] { item, item } : new[] { item }
                });
            if (path == $"actions/artifacts/{ArtifactId}")
                return JsonSerializer.SerializeToElement(Fault == "replaced" ? item with { id = ArtifactId + 1 } : item);
            throw new Exception("Unexpected artifact route.");
        }

        public byte[] DownloadArtifact(HostedRepository repository, long artifactId, long expectedLength,
            CancellationToken cancellationToken = default)
        {
            Downloads++;
            Assert.That(repository == repo && artifactId == ArtifactId && expectedLength == Content.Length,
                "Unpinned artifact download.");
            return Content;
        }

        public JsonElement Upload(HostedRepository repository, long releaseId, string name, Stream content,
            CancellationToken cancellationToken = default) => throw new Exception("Unexpected write.");
    }

    // Streaming uploaders can force a ZIP64 directory even for small inputs.
    static byte[] Zip64(byte[] input)
    {
        int end = input.Length - 22;
        var count = BitConverter.ToUInt16(input, end + 10);
        using var stream = new MemoryStream();
        using var output = new BinaryWriter(stream);
        output.Write(input, 0, end);
        output.Write(0x06064b50);
        output.Write(44L);
        output.Write((short)45);
        output.Write((short)45);
        output.Write(0L);
        output.Write((long)count);
        output.Write((long)count);
        output.Write((long)BitConverter.ToUInt32(input, end + 12));
        output.Write((long)BitConverter.ToUInt32(input, end + 16));
        output.Write(0x07064b50);
        output.Write(0);
        output.Write((long)end);
        output.Write(1);
        output.Write(0x06054b50);
        output.Write(0);
        output.Write(-1);
        output.Write(-1);
        output.Write(-1);
        output.Write((short)0);
        return stream.ToArray();
    }

    public static void Run()
    {
        Server Fixture() => new(Repo, RunId, Head, Version, "main");
        ArtifactProof Verify(Server server) => WorkflowArtifacts.Verify(server, Repo, RunId, Head, Version, Binding, default);
        var server = Fixture();
        var proof = Verify(server);
        Assert.That(proof.Id == 7 && proof.Digest == Wire.Sha(server.Content) && Wire.Digest(proof.ArchiveSha256) &&
            Wire.Digest(proof.CatalogSha256) && Wire.Digest(proof.ReceiptSha256), "Missing handoff digest.");
        void Check() => WorkflowArtifacts.Recheck(server, Repo, RunId, Head, Version, Binding, proof, default);
        Check();
        server.ArtifactId++;
        Assert.Reject<InvalidDataException>(Check);
        Assert.That(server.Downloads == 1, "Metadata recheck downloaded the payload.");
        foreach (var fault in new[] { "fork", "run", "source", "expired", "date", "old", "many", "incomplete", "replaced", "conclusion", "digest" })
        {
            server = Fixture();
            server.Fault = fault;
            Assert.Reject<InvalidDataException>(() => Verify(server));
            Assert.That(server.Downloads == (fault == "digest" ? 1 : 0), "Bad metadata reached storage.");
        }
        foreach (var fault in new[] { "catalog", "id", "file", "hash", "path", "json", "duplicate",
            "private", "profile-id", "profile-hash", "profiles", "missing-profile", "shipping" })
        {
            server = Fixture();
            server.Content = Bundle(Head, Version, fault);
            Assert.Reject<InvalidDataException>(() => Verify(server));
        }
        foreach (var bytes in new[] { Bundle(new string('a', 40), Version), Bundle(Head, "1.2.4"), new byte[10] })
        {
            server = Fixture();
            server.Content = bytes;
            Assert.Reject<InvalidDataException>(() => Verify(server));
        }
        foreach (var path in new[] { "CON.json", "..\\manifest.json", "../manifest.json", "manifest:ads.json", "/manifest.json" })
            Assert.Reject<InvalidDataException>(() => WorkflowArtifacts.Validate(Binding with { Catalog = path }));
        Assert.Reject<OperationCanceledException>(() => WorkflowArtifacts.Verify(server, Repo, RunId, Head, Version,
            Binding, new CancellationToken(true)));
        server = Fixture();
        server.Content = Zip64(server.Content);
        Assert.That(Verify(server).ArchiveSha256 == proof.ArchiveSha256, "Unexpected ZIP64 package.");
        Array.Fill(server.Content, (byte)255, server.Content.Length - 66, 8);
        Assert.Reject<InvalidDataException>(() => Verify(server));
        server = Fixture();
        server.Content[30] ^= 0x20;
        Assert.Reject<InvalidDataException>(() => Verify(server));
        server = Fixture();
        server.Content[^12] = 1;
        Assert.Reject<InvalidDataException>(() => Verify(server));
        Redirect();
    }

    static void Redirect()
    {
        const string Storage = "https://productionresultssa1.blob.core.windows.net/actions-results/run/file.zip";
        const string Signature = "?sig=redacted-sample";
        string url = Storage + Signature;
        int visits = 0;
        var result = HttpStatusCode.OK;
        Task<HttpResponseMessage> Respond(HttpRequestMessage message, CancellationToken ct)
        {
            var uri = message.RequestUri!;
            Assert.That(message.Method == HttpMethod.Get, "Unexpected storage method.");
            HttpResponseMessage Json(string text) => new() { Content = new StringContent(text) };
            if (uri.Host == "api.github.com")
            {
                Assert.That(message.Headers.Authorization?.Parameter == "fixture", "Missing account identity.");
                var api = uri.AbsolutePath switch
                {
                    "/user" => Json("""{"id":99,"type":"User"}"""),
                    "/repos/example/demo" => Json("""{"id":15,"full_name":"example/demo"}"""),
                    "/repos/example/demo/actions/artifacts/7/zip" => new HttpResponseMessage(HttpStatusCode.Found)
                        { Headers = { Location = new Uri(url) } },
                    _ => throw new Exception("Unexpected download route.")
                };
                return Task.FromResult(api);
            }
            visits++;
            Assert.That(uri.OriginalString == Storage + Signature && message.Headers.Authorization == null &&
                !message.Headers.Contains("X-GitHub-Api-Version") && !message.Headers.Contains("Cookie"), "Unsafe redirect.");
            return Task.FromResult(new HttpResponseMessage(result) { Content = new ByteArrayContent([1, 2, 3]) });
        }
        using var transport = GitHubTransport.OfflineCli(99, [Repo], TimeProvider.System, _ => "fixture", Respond);
        byte[] Read() => transport.DownloadArtifact(Repo, 7, 3);
        Assert.That(Read().SequenceEqual(new byte[] { 1, 2, 3 }), "Artifact download failed.");
        foreach (var invalid in new[] { Storage.Replace("https:", "http:"), Storage.Replace(".net/", ".net.evil/"),
            Storage.Replace("actions-results", "other"), Storage.Replace("https://", "https://user@"),
            Storage.Replace(".net/", ".net:8443/"), "https://example.blob.core.windows.net/actions-results/file.zip" })
        {
            url = invalid + Signature;
            var error = Assert.Reject<InvalidDataException>(() => Read());
            Assert.That(!error.ToString().Contains(Signature), "Signed URL disclosed.");
        }
        url = Storage + "?unrelated=1";
        Assert.Reject<InvalidDataException>(() => Read());
        Assert.That(visits == 1, "Untrusted origin contacted.");
        url = Storage + Signature;
        result = HttpStatusCode.Found;
        Assert.Reject<InvalidDataException>(() => Read());
        result = HttpStatusCode.OK;
        Assert.Reject<InvalidDataException>(() => transport.DownloadArtifact(Repo, 7, 2));
        Assert.Reject<InvalidDataException>(() => transport.DownloadArtifact(Repo, 7, int.MaxValue));
    }
}
