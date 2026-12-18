using System.Net;
using System.Text.Json;
using Vaw.Deployment;

namespace HostedTests;

// All responses and credentials are in memory. Do not invoke gh in this suite.
internal static class CliTransportTests
{
    sealed class Clock : TimeProvider
    {
        public DateTimeOffset Now = new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
        public override DateTimeOffset GetUtcNow() => Now;
    }

    public static void Run()
    {
        Assert.That(GitHubCliSession.Status(0, """[99,"example","User"]""", false) ==
            new GitHubCliStatus("authenticated", "example", 99), "Active account.");
        Assert.That(GitHubCliSession.Status(4, "discard", true) == new GitHubCliStatus("unauthenticated") &&
            GitHubCliSession.Status(1, "discard", true) == new GitHubCliStatus("unauthenticated") &&
            GitHubCliSession.Status(1, "discard", false) == new GitHubCliStatus("unavailable"),
            "Session failures must not expose CLI output.");
        foreach (var malformed in new[] { "", "not JSON", "[]", """[1,1,"User"]""", """[1,"login","Bot"]""",
            """[1,"user\nextra","User"]""", """[-1,"user","User"]""", """[1,"user",0]""", new string('a', 1100) })
            Assert.That(GitHubCliSession.Status(0, malformed, false) == new GitHubCliStatus("unavailable"),
                "Malformed CLI identity accepted.");
        Assert.Reject<OperationCanceledException>(() =>
            GitHubCliSession.CheckAsync(new CancellationToken(true)).GetAwaiter().GetResult());
        if (GitHubCliSession.StartInfo(false, "api", "user") is { } info)
        {
            Assert.That(!info.UseShellExecute && info.CreateNoWindow && info.RedirectStandardOutput &&
                info.RedirectStandardInput && info.RedirectStandardError && info.Environment["GH_PROMPT_DISABLED"] == "1" &&
                info.WorkingDirectory == Path.GetDirectoryName(info.FileName) && Path.IsPathFullyQualified(info.FileName),
                "GitHub CLI must not run in a product checkout or use the shell.");
            foreach (var key in new[] { "GH_TOKEN", "GITHUB_TOKEN", "GH_CONFIG_DIR", "GH_HOST", "GH_DEBUG",
                "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN", "HTTPS_PROXY", "BROWSER" })
                Assert.That(!info.Environment.ContainsKey(key), "Inherited GitHub CLI override: " + key);
            var login = GitHubCliSession.LoginStartInfo()!;
            Assert.That(login.FileName == info.FileName && !login.CreateNoWindow && !login.RedirectStandardOutput &&
                !login.RedirectStandardInput && !login.Environment.ContainsKey("GH_PROMPT_DISABLED") &&
                login.ArgumentList.SequenceEqual(["auth", "login", "--web", "--hostname", "github.com"]),
                "Interactive login must remain under CLI control.");
        }

        var clock = new Clock();
        var repo = new HostedRepository(90, "example", "project");
        int tokens = 0, accounts = 0, destinations = 0, calls = 0, intents = 0;
        string fault = "";
        string Secret(CancellationToken _)
        {
            tokens++;
            return fault == "malformed" ? "invalid\r\nfake-private" : "fake-private-" + tokens;
        }
        Task<HttpResponseMessage> Respond(HttpRequestMessage request, CancellationToken _)
        {
            var path = request.RequestUri!.AbsolutePath;
            Assert.That(request.RequestUri.Host == "api.github.com" &&
                request.Headers.Authorization?.Parameter == "fake-private-" + tokens, "Unexpected account credential.");
            Task<HttpResponseMessage> Answer(object data, int code = 200) => Task.FromResult(new HttpResponseMessage(
                (HttpStatusCode)code) { Content = new ByteArrayContent(JsonSerializer.SerializeToUtf8Bytes(data)) });
            if (path == "/user")
            {
                accounts++;
                Assert.That(request.Method == HttpMethod.Get, "Unexpected identity mutation.");
                return fault switch
                {
                    "expired" => Answer(new { }, 401),
                    "missing" => Answer(new { id = 99 }),
                    "switch" => Answer(new { id = 101, type = "User" }),
                    "bot" => Answer(new { id = 99, type = "Bot" }),
                    _ => Answer(new { id = 99, type = "User" })
                };
            }
            if (path == "/repos/example/project")
            {
                destinations++;
                Assert.That(request.Method == HttpMethod.Get, "Unexpected destination mutation.");
                return Answer(new { id = fault == "id" ? 91 : 90,
                    full_name = fault == "rename" ? "example/other" : "example/project" });
            }
            Assert.That(path == "/repos/example/project/releases", "Unexpected destination.");
            calls++;
            return Answer(new { }, fault == "post401" ? 401 : 200);
        }
        using var api = GitHubTransport.OfflineCli(99, [repo], clock, Secret, Respond);
        void Write() => api.SendWithIntent(repo, HttpMethod.Post, "releases", new { }, () => intents++);
        void Read() => api.Send(repo, HttpMethod.Get, "releases");
        Assert.Reject<UnauthorizedAccessException>(() => api.Send(repo with { Id = 22 }, HttpMethod.Get, ""));
        Assert.Reject<UnauthorizedAccessException>(() => api.Send(repo, HttpMethod.Post, "settings"));
        Assert.Reject<InvalidDataException>(() => api.Send(repo, HttpMethod.Get, "../secret"));
        Assert.That(tokens == 0 && accounts == 0, "No CLI access outside the approved repository and routes.");
        Read();
        Read();
        Assert.That(calls == 2 && accounts == 1 && destinations == 1, "Bounded verified read cache.");
        clock.Now = clock.Now.AddMinutes(1);
        Read();
        Assert.That(calls == 3 && accounts == 2 && destinations == 2, "Read credentials must expire.");
        Write();
        Write();
        Assert.That(intents == 2 && calls == 5 && tokens == 4 && accounts == 4 && destinations == 4,
            "Each mutation must re-check both identity and destination.");
        foreach (var error in new[] { "malformed", "switch", "missing", "expired", "bot", "id", "rename" })
        {
            fault = error;
            var denial = Assert.Reject<UnauthorizedAccessException>(Write);
            Assert.That(!denial.ToString().Contains("fake-private") && calls == 5 && intents == 2,
                "No disclosure, durable intent or write on failed verification.");
        }
        fault = "post401";
        Assert.Reject<UnauthorizedAccessException>(Write);
        Assert.That(intents == 3 && calls == 6, "Never replay a rejected write.");
    }
}
