using System.Buffers.Text;
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

// The trusted host selects one identity mode and an immutable repository allowlist.
// A live transport has no authority unless the installation bound it to an attempt.
internal sealed class GitHubTransport : IGitHubApi, IDisposable
{
    const string Api = "https://api.github.com/";
    const string Version = "2026-03-10";
    const int MaxReply = 16 * 1024 * 1024;
    readonly string issuer;
    readonly long installation;
    readonly RSA? signingKey;
    readonly long? cliAccount;
    readonly Func<CancellationToken,string>? cliToken;
    readonly TimeProvider clock;
    readonly HttpClient client;
    readonly HostedAuthority? authority;
    readonly bool fixtureOnly;
    readonly HashSet<HostedRepository> admitted;
    readonly SemaphoreSlim gate = new(1, 1);
    readonly Dictionary<(long Repository, string Permission, bool Write), Credential> cache = [];
    DateTimeOffset pausedUntil;

    sealed class Credential(string value, DateTimeOffset expires)
    {
        internal readonly string Value = value;
        internal readonly DateTimeOffset Expires = expires;
    }

    sealed class Fixture(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> respond)
        : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
            => respond(request, cancel);
    }

    internal GitHubTransport(string clientId, long installationId, RSA appKey,
        IEnumerable<HostedRepository> repositories, TimeProvider? clock = null, HostedAuthority? authority = null)
        : this(clientId, installationId, appKey, repositories, clock ?? TimeProvider.System, null, authority) { }

    internal static GitHubTransport Offline(string clientId, long installationId, RSA appKey,
        IEnumerable<HostedRepository> repositories, TimeProvider clock,
        Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> respond, HostedAuthority? authority = null)
        => new(clientId, installationId, appKey, repositories, clock, new Fixture(respond), authority);

    internal static GitHubTransport Cli(long accountId, IEnumerable<HostedRepository> repositories, HostedAuthority authority)
        => new("", 0, null, repositories, TimeProvider.System, null, authority, accountId, ReadCliToken);

    internal static GitHubTransport OfflineCli(long accountId, IEnumerable<HostedRepository> repositories,
        TimeProvider clock, Func<CancellationToken,string> credential,
        Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> respond, HostedAuthority? authority = null)
        => new("", 0, null, repositories, clock, new Fixture(respond), authority, accountId, credential);

    GitHubTransport(string clientId, long installationId, RSA? appKey,
        IEnumerable<HostedRepository> repositories, TimeProvider time, Fixture? fixture, HostedAuthority? authority,
        long? cliAccount = null, Func<CancellationToken,string>? cliToken = null)
    {
        if (cliAccount == null)
            Wire.Require(Regex.IsMatch(clientId, @"\A[a-zA-Z0-9_.-]{1,128}\z") &&
                installationId > 0 && appKey?.KeySize >= 2048 && cliToken == null, "Invalid GitHub App identity.");
        else
            Wire.Require(cliAccount > 0 && appKey == null && installationId == 0 && clientId == "" &&
                cliToken != null && (authority != null || fixture != null), "Invalid GitHub CLI identity.");
        this.cliAccount = cliAccount;
        this.cliToken = cliToken;
        issuer = clientId;
        installation = installationId;
        signingKey = appKey;
        clock = time;
        var bindings = repositories.ToArray();
        foreach (var repository in bindings) repository.Validate();
        Wire.Require(bindings.Length != 0 && bindings.Select(r => r.Id).Distinct().Count() == bindings.Length &&
            bindings.Select(r => r.FullName).Distinct(StringComparer.OrdinalIgnoreCase).Count() == bindings.Length,
            "Empty or ambiguous GitHub scope.");
        admitted = [.. bindings];
        this.authority = authority;
        fixtureOnly = fixture != null;
        client = new HttpClient(fixture is null ? new SocketsHttpHandler
        {
            AllowAutoRedirect = false, UseCookies = false, UseProxy = false,
            ConnectTimeout = TimeSpan.FromSeconds(15), PooledConnectionLifetime = TimeSpan.FromMinutes(5)
        } : fixture) { Timeout = Timeout.InfiniteTimeSpan };
    }

    internal void Guard(Policy policy, Request request, string operation)
        => (authority ?? throw new UnauthorizedAccessException("Inspection-only deployment worker."))
            .Guard(policy, request, operation);

    internal void Recheck()
    {
        if (authority != null) authority.Recheck();
        else if (!fixtureOnly) throw new UnauthorizedAccessException("No authorized deployment installation.");
    }

    public void Dispose()
    {
        cache.Clear();
        client.Dispose();
        gate.Dispose();
        // The signing key remains owned by the host.
    }

    string Jwt()
    {
        long now = clock.GetUtcNow().ToUnixTimeSeconds();
        var header = Base64Url.EncodeToString("""{"alg":"RS256","typ":"JWT"}"""u8);
        var claims = Base64Url.EncodeToString(JsonSerializer.SerializeToUtf8Bytes(new
        {
            iss = issuer, iat = now - 60, exp = now + 480
        }));
        var input = header + "." + claims;
        try
        {
            var signature = signingKey!.SignData(Encoding.ASCII.GetBytes(input), HashAlgorithmName.SHA256,
                RSASignaturePadding.Pkcs1);
            return input + "." + Base64Url.EncodeToString(signature);
        }
        catch (CryptographicException) { throw new UnauthorizedAccessException("GitHub signing key unavailable."); }
    }

    // The 2026 pull detail response omits merge_commit_sha. Both the preview
    // and integrated ancestry checks require the SHA supplied by the 2022 API.
    internal static string ApiVersion(HttpMethod method, string uriOrPath)
    {
        if (method != HttpMethod.Get) return Version;
        string route = uriOrPath.StartsWith(Api, StringComparison.Ordinal) ? uriOrPath[Api.Length..] :
            uriOrPath.StartsWith('/') ? uriOrPath[1..] : uriOrPath;
        return Regex.IsMatch(route,
            @"\Arepos/[A-Za-z0-9][A-Za-z0-9-]{0,38}/(?!\.{1,2}/)[A-Za-z0-9_.-]{1,100}/pulls/[1-9][0-9]*\z")
            ? "2022-11-28" : Version;
    }

    static HttpRequestMessage Message(HttpMethod method, string url, string secret, string? gitMime = null)
    {
        var message = new HttpRequestMessage(method, url);
        message.Headers.UserAgent.ParseAdd("VAW-deployment/1");
        message.Headers.Accept.Add(new(gitMime ?? "application/vnd.github+json"));
        if (gitMime == null)
        {
            message.Headers.Add("X-GitHub-Api-Version", ApiVersion(method, url));
            message.Headers.Authorization = new AuthenticationHeaderValue("Bearer", secret);
        }
        else
        {
            string basic = Convert.ToBase64String(Encoding.ASCII.GetBytes("x-access-token:" + secret));
            message.Headers.Authorization = new AuthenticationHeaderValue("Basic", basic);
        }
        return message;
    }

    static HttpContent Content(byte[] body, string type)
    {
        var content = new ByteArrayContent(body);
        content.Headers.ContentType = new MediaTypeHeaderValue(type);
        return content;
    }

    Credential Mint(HostedRepository repository, string permission, bool write, CancellationToken token)
    {
        Recheck();
        if (cliToken != null) return VerifyCli(repository, cliToken(token), token);
        var grants = new Dictionary<string, string> { ["metadata"] = "read", [permission] = write ? "write" : "read" };
        using var message = Message(HttpMethod.Post, $"{Api}app/installations/{installation}/access_tokens", Jwt());
        message.Content = Content(JsonSerializer.SerializeToUtf8Bytes(new
        {
            repository_ids = new[] { repository.Id }, permissions = grants
        }), "application/json");
        byte[] bytes = Exchange(message, false, false, token, mint: true);
        try
        {
            var doc = Parse(bytes, false);
            var permissions = doc.GetProperty("permissions");
            var repos = doc.GetProperty("repositories");
            var secret = doc.GetProperty("token").GetString();
            var expires = doc.GetProperty("expires_at").GetDateTimeOffset();
            var now = clock.GetUtcNow();
            if (repos.GetArrayLength() != 1 || repos[0].GetProperty("id").GetInt64() != repository.Id ||
                repos[0].GetProperty("full_name").GetString() != repository.FullName ||
                permissions.EnumerateObject().Any(p => !grants.TryGetValue(p.Name, out var level) ||
                    p.Value.GetString() != level) || permissions.GetProperty(permission).GetString() != grants[permission] ||
                expires <= now.AddMinutes(2) || expires > now.AddMinutes(65) ||
                string.IsNullOrEmpty(secret) || secret.Length > 8192 || secret.Any(c => c < '!' || c > '~'))
                throw new UnauthorizedAccessException("Unexpected GitHub installation token scope or lifetime.");
            return new Credential(secret, expires);
        }
        catch (Exception ex) when (ex is KeyNotFoundException or InvalidOperationException or FormatException)
        { throw new UnauthorizedAccessException("Incomplete GitHub installation token proof."); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    static string ReadCliToken(CancellationToken stop)
    {
        try
        {
            var command = GitHubCliSession.StartInfo(false, "auth", "token", "--hostname", "github.com")
                ?? throw new UnauthorizedAccessException("Install GitHub CLI for Windows.");
            var (code, output, _) = GitHubCliSession.ReadAsync(command, stop).GetAwaiter().GetResult();
            if (code == 0) return output.TrimEnd('\r', '\n');
        }
        catch (Exception ex) when (ex is IOException or System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            throw new UnauthorizedAccessException("Could not access the GitHub CLI session.");
        }
        throw new UnauthorizedAccessException("Sign in to GitHub CLI for github.com.");
    }

    // Unlike an App installation token, a CLI credential may cover other accounts'
    // resources. Verify this very credential, not a prior sign-in check, against
    // the two pinned numeric IDs before sending it to the approved destination.
    Credential VerifyCli(HostedRepository repository, string secret, CancellationToken token)
    {
        if (string.IsNullOrEmpty(secret) || secret.Length > 8192 ||
            !Regex.IsMatch(secret, @"\A[A-Za-z0-9_.~+/-]+=*\z"))
            throw new UnauthorizedAccessException("Invalid GitHub CLI credential.");
        JsonElement Read(string path)
        {
            using var message = Message(HttpMethod.Get, Api + path, secret);
            return Parse(Exchange(message, false, false, token), false);
        }
        try
        {
            var user = Read("user");
            if (user.GetProperty("id").GetInt64() != cliAccount || user.GetProperty("type").GetString() != "User")
                throw new UnauthorizedAccessException("GitHub CLI account differs from the approved identity.");
            var repo = Read("repos/" + repository.FullName);
            if (repo.GetProperty("id").GetInt64() != repository.Id ||
                repo.GetProperty("full_name").GetString() != repository.FullName)
                throw new UnauthorizedAccessException("GitHub CLI repository differs from the approved destination.");
            // Reads may reuse verification for at most a minute (two-minute
            // refresh margin). Every mutation independently verifies the session.
            return new Credential(secret, clock.GetUtcNow().AddMinutes(3));
        }
        catch (Expired) { throw new UnauthorizedAccessException("GitHub CLI authentication expired."); }
        catch (Exception ex) when (ex is KeyNotFoundException or InvalidOperationException or FormatException)
        { throw new UnauthorizedAccessException("Incomplete GitHub CLI identity proof."); }
    }

    static JsonElement Parse(byte[] bytes, bool write)
    {
        if (bytes.Length == 0) return default;
        try { return JsonSerializer.Deserialize<JsonElement>(bytes, new JsonSerializerOptions { AllowDuplicateProperties = false }); }
        catch (JsonException)
        {
            if (write) throw new Uncertain("Malformed GitHub write response. Reconcile before retry.");
            throw new InvalidDataException("Invalid GitHub JSON response.");
        }
    }

    // Serialise token issuance and calls per installation. A read can renew once
    // after a 401. Mutations must always return to the coordinator for inspection.
    byte[] Request(HostedRepository repository, HttpMethod method, string url, string permission,
        CancellationToken cancel, HttpContent? content = null, bool allowMissing = false, string? gitMime = null,
        Action? beforeWrite = null, int? artifactLength = null)
    {
        bool write = method != HttpMethod.Get;
        if (!admitted.Contains(repository))
            throw new UnauthorizedAccessException("GitHub repository outside the installation binding.");
        Recheck();
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        deadline.CancelAfter(TimeSpan.FromMinutes(write ? 15 : 2));
        try
        {
            gate.Wait(deadline.Token);
            try
            {
                if (clock.GetUtcNow() < pausedUntil) throw new RetryLater("GitHub request budget is paused.");
                var key = (repository.Id, permission, write);
                for (int attempt = 0; ; attempt++)
                {
                    Credential credential;
                    if (cliToken != null && write)
                        credential = Mint(repository, permission, true, deadline.Token);
                    else if (!cache.TryGetValue(key, out credential!) ||
                        credential.Expires <= clock.GetUtcNow().AddMinutes(2))
                        cache[key] = credential = Mint(repository, permission, write, deadline.Token);
                    using var message = Message(method, url, credential.Value, gitMime);
                    message.Content = content;
                    // A token request can fail before the mutation is even possible.
                    // Make the intent durable immediately before handing off to HTTP.
                    deadline.Token.ThrowIfCancellationRequested();
                    if (write && beforeWrite != null)
                    {
                        Recheck();
                        beforeWrite();
                    }
                    try { return Exchange(message, write, allowMissing, deadline.Token, gitMime, artifactLength: artifactLength); }
                    catch (Expired)
                    {
                        cache.Remove(key);
                        if (write || attempt != 0) throw new UnauthorizedAccessException("GitHub credential rejected.");
                    }
                }
            }
            finally { gate.Release(); }
        }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested)
        { throw new TimeoutException("GitHub request deadline reached."); }
    }

    sealed class Expired : Exception;

    byte[] Exchange(HttpRequestMessage request, bool write, bool allowMissing, CancellationToken token,
        string? gitMime = null, bool mint = false, int? artifactLength = null)
    {
        // Check cached credentials too. A mint, wait or durable intent may outlive approval.
        Recheck();
        try
        {
            using var response = client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token)
                .GetAwaiter().GetResult();
            int code = (int)response.StatusCode;
            string diagnostic = $"GitHub {(mint ? "authentication" : request.Method.Method)} returned HTTP {code}.";
            if (!mint && code == 401) throw new Expired();
            if (code == 404 && allowMissing && !write) return [];
            if (code == 429 || code == 403 && (response.Headers.RetryAfter != null ||
                response.Headers.TryGetValues("X-RateLimit-Remaining", out var remaining) && remaining.Contains("0")))
            {
                var now = clock.GetUtcNow();
                var retry = response.Headers.RetryAfter;
                pausedUntil = retry?.Date ?? now.Add(retry?.Delta ?? TimeSpan.FromMinutes(1));
                if (response.Headers.TryGetValues("X-RateLimit-Reset", out var resets) &&
                    long.TryParse(resets.FirstOrDefault(), CultureInfo.InvariantCulture, out long reset) &&
                    reset > pausedUntil.ToUnixTimeSeconds() && reset <= DateTimeOffset.MaxValue.ToUnixTimeSeconds())
                    pausedUntil = DateTimeOffset.FromUnixTimeSeconds(reset);
                throw new RetryLater(diagnostic);
            }
            if (code is 401 or 403) throw new UnauthorizedAccessException(diagnostic);
            if (code == 408 || code >= 500)
            {
                if (write) throw new Uncertain(diagnostic + " Reconcile before retry.");
                throw new RetryLater(diagnostic);
            }
            if (artifactLength is int length)
            {
                if (code != 302) throw new InvalidDataException("Expected an Actions archive redirect.");
                return ReadArtifact(response, length, token);
            }
            if (!response.IsSuccessStatusCode || mint && code != 201)
                throw new InvalidDataException(diagnostic);
            if (gitMime != null && (code != 200 || response.Content.Headers.ContentType?.MediaType != gitMime))
                throw new InvalidDataException("Invalid Git service reply.");
            if (code == 204) return [];
            int max = mint ? 256 * 1024 : MaxReply;
            if (response.Content.Headers.ContentLength > max)
                throw new InvalidDataException("GitHub response exceeds size limit.");
            using var stream = response.Content.ReadAsStreamAsync(token).GetAwaiter().GetResult();
            using var output = new MemoryStream();
            var buffer = new byte[16384];
            int count;
            while ((count = stream.ReadAsync(buffer.AsMemory(), token).AsTask().GetAwaiter().GetResult()) != 0)
            {
                if (output.Length + count > max) throw new InvalidDataException("Oversized GitHub response.");
                output.Write(buffer, 0, count);
            }
            // A failed-job rerun can return an empty 201. The next attempt on
            // the pinned run is the evidence that the rerun actually started.
            if (output.Length == 0 && code == 201 && request.Method == HttpMethod.Post &&
                request.RequestUri is { Host: "api.github.com" } uri &&
                Regex.IsMatch(uri.PathAndQuery, @"\A/repos/[^/]+/[^/]+/actions/runs/[1-9][0-9]*/rerun-failed-jobs\z"))
                return [];
            if (output.Length == 0) throw new InvalidDataException("Unexpected empty GitHub response.");
            return output.ToArray();
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or OperationCanceledException or TimeoutException)
        {
            if (write) throw new Uncertain("GitHub write acknowledgment lost. Reconcile before retry.");
            token.ThrowIfCancellationRequested();
            throw new RetryLater("GitHub communication failed.");
        }
        catch (InvalidDataException) when (write)
        { throw new Uncertain("Unverified GitHub write response. Reconcile before retry."); }
    }

    public byte[] DownloadArtifact(HostedRepository repository, long artifactId, long expectedLength,
        CancellationToken cancellationToken = default)
    {
        Wire.Require(artifactId > 0 && expectedLength is > 0 and <= WorkflowArtifacts.MaxArchive,
            "Invalid Actions archive request.");
        return Request(repository, HttpMethod.Get,
            $"{Api}repos/{repository.FullName}/actions/artifacts/{artifactId}/zip", "actions", cancellationToken,
            artifactLength: (int)expectedLength);
    }

    // Only the API GET carries credentials. Follow one short-lived, signed storage
    // redirect with a new request. Never pass the URL or response body to diagnostics.
    byte[] ReadArtifact(HttpResponseMessage redirect, int length, CancellationToken token)
    {
        if (!redirect.Headers.NonValidated.TryGetValues("Location", out var locations) || locations.Count != 1)
            throw new InvalidDataException("Missing Actions archive location.");
        var raw = locations.First();
        if (raw.Length > 8192 || raw.Any(c => c is < '!' or > '~' or '\\' or '#') ||
            !Uri.TryCreate(raw, UriKind.Absolute, out var target) || target.Scheme != Uri.UriSchemeHttps ||
            !target.IsDefaultPort || target.UserInfo != "" || !Regex.IsMatch(target.Query, @"[?&]sig=[^&]+") ||
            !Regex.IsMatch(target.Host, @"\Aproductionresultssa[0-9]{1,4}\.blob\.core\.windows\.net\z") ||
            !Regex.IsMatch(target.AbsolutePath, @"\A/actions-results/[a-zA-Z0-9._/-]+\z") ||
            raw.Split('?', 2)[0] != target.GetLeftPart(UriPartial.Path))
            throw new InvalidDataException("Untrusted Actions archive location.");

        Recheck();
        using var request = new HttpRequestMessage(HttpMethod.Get, target);
        using var response = client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token)
            .GetAwaiter().GetResult();
        if (response.StatusCode is HttpStatusCode.RequestTimeout or HttpStatusCode.TooManyRequests ||
            (int)response.StatusCode >= 500) throw new RetryLater("Actions archive storage unavailable.");
        Wire.Require(response.StatusCode == HttpStatusCode.OK &&
            (response.Content.Headers.ContentLength is not long size || size == length) &&
            response.Content.Headers.ContentEncoding.Count == 0, "Unexpected Actions archive response.");
        using var stream = response.Content.ReadAsStreamAsync(token).GetAwaiter().GetResult();
        var bytes = new byte[length];
        stream.ReadExactlyAsync(bytes, token).AsTask().GetAwaiter().GetResult();
        Wire.Require(stream.ReadAsync(new byte[1].AsMemory(), token).AsTask().GetAwaiter().GetResult() == 0,
            "Oversized Actions archive response.");
        return bytes;
    }

    static string Grant(HttpMethod method, string path)
    {
        var route = path.Split('?', 2)[0];
        if (path.Length > 8192 || path.Any(c => c < '!' || c > '~') || path.Contains('#') ||
            path.Contains('\\') || route.Contains(':') ||
            route.Length > 0 && Uri.UnescapeDataString(route).Split('/').Any(part =>
                part is "" or "." or ".." || part.Any(c => c < ' ' || c is '\\' or '%' or ':' or '?' or '#')))
            throw new InvalidDataException("Invalid GitHub repository path.");
        if (method == HttpMethod.Get)
        {
            if (route.StartsWith("actions/", StringComparison.Ordinal)) return "actions";
            if (route.StartsWith("check-runs/", StringComparison.Ordinal)) return "checks";
            if (route is "pulls" || route.StartsWith("pulls/", StringComparison.Ordinal)) return "pull_requests";
            return route.Length == 0 ? "metadata" : "contents";
        }
        if (method == HttpMethod.Post)
        {
            if (path == "pulls") return "pull_requests";
            if (path is "releases" or "git/commits" or "git/refs") return "contents";
            if (Regex.IsMatch(path, @"\Aactions/(workflows/[1-9][0-9]*/dispatches|runs/[1-9][0-9]*/rerun-failed-jobs)\z"))
                return "actions";
        }
        if (method == HttpMethod.Patch && Regex.IsMatch(path, @"\Apulls/[1-9][0-9]*\z")) return "pull_requests";
        if (method == HttpMethod.Patch && Regex.IsMatch(path, @"\Areleases/[1-9][0-9]*\z") ||
            method == HttpMethod.Put && Regex.IsMatch(path, @"\Apulls/[1-9][0-9]*/merge\z")) return "contents";
        throw new UnauthorizedAccessException("GitHub endpoint is outside the admitted operations.");
    }

    public JsonElement Send(HostedRepository repository, HttpMethod method, string path, object? body = null,
        CancellationToken cancellationToken = default, bool allowMissing = false)
        => SendCore(repository, method, path, body, cancellationToken, allowMissing, null);

    public JsonElement SendWithIntent(HostedRepository repository, HttpMethod method, string path, object? body,
        Action beforeWrite, CancellationToken cancellationToken = default)
        => SendCore(repository, method, path, body, cancellationToken, false, beforeWrite);

    JsonElement SendCore(HostedRepository repository, HttpMethod method, string path, object? body,
        CancellationToken cancellationToken, bool allowMissing, Action? beforeWrite)
    {
        Wire.Require(method == HttpMethod.Get ? body == null : !allowMissing, "Invalid GitHub request flags.");
        string permission = Grant(method, path);
        string url = $"{Api}repos/{repository.FullName}" + (path.Length == 0 ? "" : "/" + path);
        using var content = body == null ? null : Content(JsonSerializer.SerializeToUtf8Bytes(body), "application/json");
        return Parse(Request(repository, method, url, permission, cancellationToken, content, allowMissing,
            beforeWrite: beforeWrite),
            method != HttpMethod.Get);
    }

    public JsonElement Upload(HostedRepository repository, long releaseId, string name,
        Stream content, CancellationToken cancellationToken = default)
        => UploadWithIntent(repository, releaseId, name, content, () => {}, cancellationToken);

    public JsonElement UploadWithIntent(HostedRepository repository, long releaseId, string name, Stream content,
        Action beforeWrite, CancellationToken cancellationToken = default)
    {
        Recheck();
        Wire.Require(releaseId > 0 && name.Length is > 0 and <= 255 && name is not ("." or "..") &&
            !name.Any(c => c is '/' or '\\' || char.IsControl(c)) &&
            content.CanRead && content.CanSeek && content.Position == 0 && content.Length > 0, "Invalid release asset.");
        string url = $"https://uploads.github.com/repos/{repository.FullName}/releases/{releaseId}/assets?name=" +
            Uri.EscapeDataString(name);
        using var data = new StreamContent(content);
        data.Headers.ContentType = new("application/octet-stream");
        data.Headers.ContentLength = content.Length;
        return Parse(Request(repository, HttpMethod.Post, url, "contents", cancellationToken, data,
            beforeWrite: beforeWrite), true);
    }

    public byte[] AdvertiseRefs(HostedRepository repository, CancellationToken cancellationToken = default)
        => Request(repository, HttpMethod.Get,
            $"https://github.com/{repository.FullName}.git/info/refs?service=git-receive-pack",
            "contents", cancellationToken, gitMime: "application/x-git-receive-pack-advertisement");

    public byte[] ReceivePack(HostedRepository repository, byte[] request, CancellationToken cancellationToken = default)
    {
        Recheck();
        Wire.Require(request.Length > 0, "Empty Git request.");
        using var data = Content(request, "application/x-git-receive-pack-request");
        return Request(repository, HttpMethod.Post, $"https://github.com/{repository.FullName}.git/git-receive-pack",
            "contents", cancellationToken, data, gitMime: "application/x-git-receive-pack-result");
    }
}
