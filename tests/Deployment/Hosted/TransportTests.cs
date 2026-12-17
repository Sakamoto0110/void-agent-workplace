using System.Buffers.Text;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Security.Cryptography;
using Vaw.Deployment;

namespace HostedTests;

// No HTTP listener, environment credential or repository access is used.
internal static class TransportTests
{
    sealed class Clock : TimeProvider
    {
        public DateTimeOffset Now = new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
        public override DateTimeOffset GetUtcNow() => Now;
    }

    static HttpResponseMessage Json(object body, int code = 200) =>
        new((HttpStatusCode)code) { Content = new ByteArrayContent(JsonSerializer.SerializeToUtf8Bytes(body)) };

    public static void Run()
    {
        const string detail = "repos/lab-team/pkg.test_1/pulls/14";
        foreach (var path in new[] { detail, "/" + detail, "https://api.github.com/" + detail })
            Assert.That(GitHubTransport.ApiVersion(HttpMethod.Get, path) == "2022-11-28", "pull detail revision");
        foreach (var method in new[] { HttpMethod.Post, HttpMethod.Patch, HttpMethod.Put, HttpMethod.Delete, HttpMethod.Head })
            Assert.That(GitHubTransport.ApiVersion(method, detail) == "2026-03-10", "non-GET pull revision");
        foreach (var path in new[]
        {
            "pulls/14", "repos/lab/app/pulls", "repos/lab/app/pulls?state=all", "repos/lab/app/pulls/0",
            "repos/lab/app/pulls/01", "repos/lab/app/pulls/14x", "repos/lab/app/issues/14", "repos/lab/../pulls/14",
            detail + "/merge", detail + "/files", detail + "/", detail + "?x=1", detail + "#fragment",
            "https://example.invalid/" + detail, "https://api.github.com.example.invalid/" + detail,
            "https://api.github.com//" + detail, "prefix/" + detail
        })
            Assert.That(GitHubTransport.ApiVersion(HttpMethod.Get, path) == "2026-03-10", "wrong revision for " + path);

        using var rsa = RSA.Create(2048);
        var clock = new Clock();
        var repo = new HostedRepository(90, "lab", "app");
        const string clientId = "lab-client";
        int issued = 0, calls = 0;
        string fault = "";
        string expectedGrant = "contents", expectedLevel = "read";
        var tokens = new Dictionary<(string, string), string>();
        async Task<HttpResponseMessage> Reply(HttpRequestMessage request, CancellationToken cancel)
        {
            var uri = request.RequestUri!;
            var auth = request.Headers.Authorization!;
            Assert.That(uri.Scheme == "https" && uri.IsDefaultPort && uri.UserInfo == "", "untrusted origin");
            if (uri.Host != "github.com")
            {
                var detailRead = request.Method == HttpMethod.Get && uri.PathAndQuery == "/repos/lab/app/pulls/99";
                Assert.That(request.Headers.GetValues("X-GitHub-Api-Version").Single() ==
                    (detailRead ? "2022-11-28" : "2026-03-10"), "version");
            }
            if (uri.AbsolutePath == "/app/installations/123/access_tokens")
            {
                Assert.That(uri.Host == "api.github.com" && request.Method == HttpMethod.Post &&
                    auth.Scheme == "Bearer", "installation exchange");
                var jwt = auth.Parameter!.Split('.');
                var claims = JsonSerializer.Deserialize<JsonElement>(Base64Url.DecodeFromChars(jwt[1]));
                var now = clock.Now.ToUnixTimeSeconds();
                Assert.That(claims.GetProperty("iat").GetInt64() == now - 60 &&
                    claims.GetProperty("exp").GetInt64() == now + 480 &&
                    claims.GetProperty("iss").GetString() == clientId &&
                    rsa.VerifyData(Encoding.ASCII.GetBytes(jwt[0] + "." + jwt[1]), Base64Url.DecodeFromChars(jwt[2]),
                        HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1), "invalid signed App identity");
                var asked = JsonSerializer.Deserialize<JsonElement>(await request.Content!.ReadAsStringAsync(cancel));
                var grants = asked.GetProperty("permissions").Deserialize<Dictionary<string, string>>()!;
                Assert.That(asked.GetProperty("repository_ids").EnumerateArray().Single().GetInt64() == 90 &&
                    grants[expectedGrant] == expectedLevel && grants["metadata"] == "read" &&
                    grants.Count == (expectedGrant == "metadata" ? 1 : 2), "excessive token grants");
                if (fault == "grant") grants["administration"] = "write";
                if (fault == "mint-unavailable") return Json(new { }, 503);
                var value = "lab-private-" + ++issued;
                tokens[(expectedGrant, expectedLevel)] = value;
                return Json(new
                {
                    token = value, expires_at = clock.Now.AddMinutes(fault == "stale" ? 1 : 60),
                    permissions = grants, repositories = new[] { new { id = fault == "moved" ? 999 : 90, full_name = "lab/app" } }
                }, 201);
            }
            calls++;
            var secret = tokens[(expectedGrant, expectedLevel)];
            if (uri.Host == "github.com")
            {
                Assert.That(auth.Scheme == "Basic" && Encoding.ASCII.GetString(Convert.FromBase64String(auth.Parameter!)) ==
                    "x-access-token:" + secret, "Git auth");
                var push = request.Method == HttpMethod.Post;
                Assert.That(uri.PathAndQuery == (push ? "/lab/app.git/git-receive-pack" :
                    "/lab/app.git/info/refs?service=git-receive-pack"), "Git URL");
                if (push) Assert.That((await request.Content!.ReadAsByteArrayAsync(cancel)).SequenceEqual("pack"u8.ToArray()),
                    "Git payload");
                var reply = new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent("0000"u8.ToArray()) };
                reply.Content.Headers.ContentType = new("application/x-git-receive-pack-" + (push ? "result" : "advertisement"));
                return reply;
            }
            Assert.That(auth.Scheme == "Bearer" && auth.Parameter == secret, "wrong installation token");
            if (uri.Host == "uploads.github.com")
            {
                Assert.That(uri.PathAndQuery == "/repos/lab/app/releases/7/assets?name=one%20two.zip" &&
                    request.Content!.Headers.ContentLength == 4 &&
                    (await request.Content.ReadAsByteArrayAsync(cancel)).SequenceEqual("blob"u8.ToArray()), "exact release upload");
                return Json(new { id = 2 }, 201);
            }
            Assert.That(uri.Host == "api.github.com" && uri.AbsolutePath.StartsWith("/repos/lab/app/", StringComparison.Ordinal),
                "untrusted destination");
            if (fault == "expired") { fault = ""; return Json(new { secret }, 401); }
            if (fault == "limited")
            {
                var result = Json(new { secret }, 429);
                result.Headers.RetryAfter = new(TimeSpan.FromMinutes(2));
                return result;
            }
            if (fault == "lost") throw new HttpRequestException(secret);
            if (fault == "redirect")
            {
                var result = Json(new { secret }, 302);
                result.Headers.Location = new Uri("https://example.invalid/" + secret);
                return result;
            }
            if (fault == "oversize")
            {
                var result = Json(new { secret });
                result.Content.Headers.ContentLength = long.MaxValue;
                return result;
            }
            if (fault == "absent") return Json(new { secret }, 404);
            if (fault == "empty") return new HttpResponseMessage(HttpStatusCode.NoContent);
            if (fault == "empty-created") return new HttpResponseMessage(HttpStatusCode.Created);
            if (fault == "empty-ok") return new HttpResponseMessage(HttpStatusCode.OK);
            return Json(new { id = 1 });
        }

        using var transport = GitHubTransport.Offline(clientId, 123, rsa, [repo], clock, Reply);
        JsonElement Read() => transport.Send(repo, HttpMethod.Get, "branches/topic%2Ffeature");
        JsonElement Dispatch() => transport.Send(repo, HttpMethod.Post, "actions/workflows/7/dispatches", new { @ref = "main" });
        foreach (var path in new[] { "/pulls", "../x", "git/%2e%2e/refs", "git/%252e%252e/refs", "https://example.invalid/x", "ref#x" })
            Assert.Reject<InvalidDataException>(() => transport.Send(repo, HttpMethod.Get, path));
        Assert.Reject<UnauthorizedAccessException>(() => transport.Send(repo with { Id = 999 }, HttpMethod.Get, ""));
        Assert.Reject<UnauthorizedAccessException>(() => transport.Send(repo, HttpMethod.Delete, "git/refs/heads/main"));
        Assert.That(issued == 0 && calls == 0, "invalid request accessed the provider");
        foreach (var bad in new[] { "stale", "grant", "moved" })
        {
            fault = bad;
            Assert.Reject<UnauthorizedAccessException>(() => Read());
        }
        Assert.That(calls == 0, "invalid token used");
        fault = "";
        Read();
        var first = issued;
        transport.Send(repo, HttpMethod.Get, "git/ref/heads/release/protection");
        transport.Send(repo, HttpMethod.Get, "branches/protection");
        Assert.That(first == issued, "Branch names must not change the permission grant.");
        clock.Now = clock.Now.AddMinutes(57);
        Read();
        Assert.That(issued == first, "token cache missed");
        clock.Now = clock.Now.AddMinutes(1);
        Read();
        Assert.That(issued == first + 1, "token refresh margin");
        fault = "expired";
        Read();
        Assert.That(issued == first + 2, "401 on safe read");
        fault = "redirect";
        int before = calls;
        var rejection = Assert.Reject<InvalidDataException>(() => Read());
        Assert.That(calls == before + 1 && !rejection.ToString().Contains("lab-private"), "redirect leaked a credential");
        fault = "oversize";
        Assert.Reject<InvalidDataException>(() => Read());
        fault = "absent";
        Assert.That(transport.Send(repo, HttpMethod.Get, "releases/latest", allowMissing: true).ValueKind == JsonValueKind.Undefined,
            "optional lookup");
        Assert.Reject<InvalidDataException>(() => Read());
        fault = "limited";
        Assert.Reject<RetryLater>(() => Read());
        before = calls;
        Assert.Reject<RetryLater>(() => Read());
        Assert.That(calls == before, "rate limit ignored");
        clock.Now = clock.Now.AddMinutes(2);
        fault = "";
        transport.AdvertiseRefs(repo);
        expectedLevel = "write";
        transport.ReceivePack(repo, "pack"u8.ToArray());
        using var asset = new MemoryStream("blob"u8.ToArray());
        transport.Upload(repo, 7, "one two.zip", asset);
        transport.Send(repo, HttpMethod.Put, "pulls/99/merge", new { sha = new string('a', 40) });
        expectedGrant = "pull_requests";
        expectedLevel = "read";
        transport.Send(repo, HttpMethod.Get, "pulls?state=all");
        transport.Send(repo, HttpMethod.Get, "pulls/99");
        transport.Send(repo, HttpMethod.Get, "pulls/99/files");
        expectedLevel = "write";
        transport.Send(repo, HttpMethod.Patch, "pulls/99", new { state = "closed" });
        expectedGrant = "actions";
        int intents = 0;
        before = calls;
        fault = "mint-unavailable";
        Assert.Reject<RetryLater>(() => transport.SendWithIntent(repo, HttpMethod.Post,
            "actions/workflows/7/dispatches", new { @ref = "main" }, () => intents++));
        Assert.That(intents == 0 && calls == before, "A failed token request must not create a dispatch intent.");
        fault = "expired";
        before = calls;
        Assert.Reject<UnauthorizedAccessException>(() => transport.SendWithIntent(repo, HttpMethod.Post,
            "actions/workflows/7/dispatches", new { @ref = "main" }, () => intents++));
        Assert.That(intents == 1, "Exactly one intent before a rejected write.");
        Assert.That(calls == before + 1, "replayed write on 401");
        fault = "lost";
        var unknown = Assert.Reject<Uncertain>(() => Dispatch());
        Assert.That(calls == before + 2 && !unknown.ToString().Contains("lab-private"), "unsafe write retry or diagnostic");
        fault = "empty";
        Assert.That(Dispatch().ValueKind == JsonValueKind.Undefined, "HTTP 204");
        JsonElement Rerun() => transport.Send(repo, HttpMethod.Post, "actions/runs/42/rerun-failed-jobs");
        fault = "empty-created";
        before = calls;
        Assert.That(Rerun().ValueKind == JsonValueKind.Undefined && calls == before + 1, "empty rerun HTTP 201");
        Assert.Reject<Uncertain>(() => Dispatch());
        fault = "empty-ok";
        Assert.Reject<Uncertain>(() => Rerun());
        Assert.That(calls == before + 3, "replayed ambiguous empty response");
        using var held = new GitHubTransport(clientId, 123, rsa, [repo], clock);
        Assert.Reject<UnauthorizedAccessException>(() => held.Send(repo, HttpMethod.Post, "releases", new { }));
        Assert.Reject<UnauthorizedAccessException>(() => held.ReceivePack(repo, [1]));
        Assert.Reject<UnauthorizedAccessException>(() => held.Upload(repo, 1, "asset", asset));
    }
}
