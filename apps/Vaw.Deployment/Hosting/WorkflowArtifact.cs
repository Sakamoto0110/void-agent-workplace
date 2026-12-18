using System.Buffers.Binary;
using System.IO.Compression;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Vaw.Deployment;

internal sealed record WorkflowArtifact(string Name, string Archive, string Catalog, string Receipt,
    string ShippingProfile);
internal sealed record ArtifactProof(long Id, string Digest, string ArchiveSha256, string CatalogSha256, string ReceiptSha256);

// Resolve a signed binding's names against one successful producer run. Never
// extract the untrusted archive or follow a URL supplied in artifact metadata.
internal static class WorkflowArtifacts
{
    internal const int MaxArchive = 96 * 1024 * 1024;
    const int MaxDocument = 4 * 1024 * 1024;
    const int MaxEntries = 4096;
    sealed record Metadata(long Id, long Size, string Digest, DateTimeOffset Created, DateTimeOffset Expires);
    sealed record Member(long Size, string Hash, byte[] Bytes);

    static bool SafePath(string path) => path is { Length: > 0 and <= 512 } &&
        path.Split('/').All(p => p.Length is > 0 and <= 255 && p[^1] is not ('.' or ' ') &&
            Regex.IsMatch(p, @"\A[A-Za-z0-9_+(). -]+\z") &&
            !Regex.IsMatch(p.Split('.')[0].TrimEnd(), @"\A(?:CON|NUL|AUX|PRN|COM[0-9]|LPT[0-9])\z",
                RegexOptions.IgnoreCase | RegexOptions.CultureInvariant));

    internal static void Validate(WorkflowArtifact artifact)
    {
        Wire.Require(artifact != null && SafePath(artifact.Name) && !artifact.Name.Contains('/') &&
            SafePath(artifact.Archive) && artifact.Archive.EndsWith(".zip", StringComparison.OrdinalIgnoreCase) &&
            SafePath(artifact.Catalog) && artifact.Catalog.EndsWith(".json", StringComparison.OrdinalIgnoreCase) &&
            SafePath(artifact.ShippingProfile) && artifact.ShippingProfile.EndsWith(".json", StringComparison.OrdinalIgnoreCase) &&
            !artifact.ShippingProfile.Equals(artifact.Catalog, StringComparison.OrdinalIgnoreCase) &&
            SafePath(artifact.Receipt) && artifact.Receipt.EndsWith(".json", StringComparison.OrdinalIgnoreCase),
            "Invalid workflow artifact binding.");
    }

    static Metadata Resolve(IGitHubApi api, HostedRepository repo, long runId, string commit, string version,
        WorkflowArtifact artifact, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        repo.Validate();
        Validate(artifact);
        Wire.Require(runId > 0 && Wire.Commit(commit) && !string.IsNullOrWhiteSpace(version),
            "Invalid artifact source.");
        JsonElement Get(string path) => api.Send(repo, HttpMethod.Get, path, cancellationToken: ct);
        try
        {
            var run = Get($"actions/runs/{runId}");
            var branch = run.GetProperty("head_branch").GetString();
            var started = run.GetProperty("run_started_at").GetDateTimeOffset();
            Wire.Require(run.GetProperty("id").GetInt64() == runId && !string.IsNullOrEmpty(branch) &&
                run.GetProperty("head_sha").GetString() == commit &&
                run.GetProperty("repository").GetProperty("id").GetInt64() == repo.Id &&
                run.GetProperty("head_repository").GetProperty("id").GetInt64() == repo.Id &&
                run.GetProperty("status").GetString() == "completed" && run.GetProperty("conclusion").GetString() == "success",
                "Unexpected artifact producer.");
            Metadata Describe(JsonElement row)
            {
                var source = row.GetProperty("workflow_run");
                var meta = new Metadata(row.GetProperty("id").GetInt64(), row.GetProperty("size_in_bytes").GetInt64(),
                    row.GetProperty("digest").GetString() ?? "", row.GetProperty("created_at").GetDateTimeOffset(),
                    row.GetProperty("expires_at").GetDateTimeOffset());
                Wire.Require(meta.Id > 0 && meta.Size is > 0 and <= MaxArchive && meta.Created >= started &&
                    meta.Expires > meta.Created && meta.Expires > DateTimeOffset.UtcNow &&
                    !row.GetProperty("expired").GetBoolean() && row.GetProperty("name").GetString() == artifact.Name &&
                    meta.Digest.StartsWith("sha256:", StringComparison.Ordinal) && Wire.Digest(meta.Digest[7..]) &&
                    source.GetProperty("id").GetInt64() == runId && source.GetProperty("repository_id").GetInt64() == repo.Id &&
                    source.GetProperty("head_repository_id").GetInt64() == repo.Id &&
                    source.GetProperty("head_sha").GetString() == commit && source.GetProperty("head_branch").GetString() == branch,
                    "Expired or mismatched Actions artifact.");
                return meta with { Digest = meta.Digest[7..] };
            }

            var page = Get($"actions/runs/{runId}/artifacts?per_page=100&page=1");
            var rows = page.GetProperty("artifacts");
            Wire.Require(rows.GetArrayLength() is > 0 and <= 100 &&
                rows.GetArrayLength() == page.GetProperty("total_count").GetInt32(), "Incomplete artifact inventory.");
            var matches = rows.EnumerateArray().Where(r => string.Equals(r.GetProperty("name").GetString(),
                artifact.Name, StringComparison.OrdinalIgnoreCase)).ToArray();
            Wire.Require(matches.Length == 1, "Missing or ambiguous Actions artifact.");
            var metadata = Describe(matches[0]);
            Wire.Require(metadata == Describe(Get($"actions/artifacts/{metadata.Id}")), "Actions artifact changed.");
            return metadata;
        }
        catch (Exception e) when (e is KeyNotFoundException or InvalidOperationException or FormatException or JsonException)
        { throw new InvalidDataException("Malformed Actions artifact response."); }
    }

    internal static void Recheck(IGitHubApi api, HostedRepository repository, long runId, string commit, string version,
        WorkflowArtifact artifact, ArtifactProof expected, CancellationToken ct)
    {
        var meta = Resolve(api, repository, runId, commit, version, artifact, ct);
        Wire.Require(expected != null && meta.Id == expected.Id && meta.Digest == expected.Digest &&
            Wire.Digest(expected.ArchiveSha256) && Wire.Digest(expected.CatalogSha256) && Wire.Digest(expected.ReceiptSha256),
            "Pinned Actions artifact changed.");
    }

    internal static ArtifactProof Verify(IGitHubApi api, HostedRepository repository, long runId, string commit,
        string version, WorkflowArtifact artifact, CancellationToken ct)
    {
        var meta = Resolve(api, repository, runId, commit, version, artifact, ct);
        byte[] content = api.DownloadArtifact(repository, meta.Id, meta.Size, ct);
        Wire.Require(content.Length == meta.Size && Wire.Sha(content) == meta.Digest, "Actions archive digest mismatch.");
        var outer = Inspect(content, artifact.Receipt, artifact.Archive, ct);
        var archive = outer[artifact.Archive];
        var receipt = outer[artifact.Receipt];
        var inner = Inspect(archive.Bytes, artifact.Catalog, artifact.ShippingProfile, ct);
        var catalog = inner[artifact.Catalog];
        try
        {
            var manifest = Wire.Parse<JsonElement>(catalog.Bytes);
            var release = Wire.Parse<JsonElement>(receipt.Bytes);
            var sdk = release.GetProperty("sdkId").GetString();
            Wire.Require(release.GetProperty("schemaVersion").GetInt32() == 1 &&
                manifest.GetProperty("schemaVersion").GetInt32() == 1 &&
                release.GetProperty("sourceCommit").GetString() == commit &&
                release.GetProperty("productVersion").GetString() == version &&
                release.GetProperty("sdkCatalogSha256").GetString() == catalog.Hash &&
                manifest.GetProperty("distributionClass").GetString() == "public" &&
                manifest.GetProperty("productVersion").GetString() == version &&
                sdk != null && Wire.Digest(sdk) && manifest.GetProperty("sdkId").GetString() == sdk,
                "Artifact receipt does not identify the selected package.");
            var shipping = manifest.GetProperty("profiles").EnumerateArray().Single(p =>
                p.GetProperty("profile").GetString() == "shipping" && p.GetProperty("configuration").GetString() == "Release");
            var profile = inner[artifact.ShippingProfile];
            var identity = Wire.Parse<JsonElement>(profile.Bytes);
            var build = release.GetProperty("shippingBuildId").GetString();
            Wire.Require(build != null && Wire.Digest(build) && shipping.GetProperty("sdkBuildId").GetString() == build &&
                shipping.GetProperty("manifest").GetString() == artifact.ShippingProfile &&
                shipping.GetProperty("manifestSha256").GetString() == profile.Hash &&
                identity.GetProperty("distributionClass").GetString() == "public" &&
                identity.GetProperty("productVersion").GetString() == version &&
                identity.GetProperty("profile").GetString() == "shipping" &&
                identity.GetProperty("configuration").GetString() == "Release" &&
                identity.GetProperty("sdkBuildId").GetString() == build, "Shipping profile and receipt disagree.");
            var archives = CheckFiles(release.GetProperty("archives"), "name", outer);
            Wire.Require(archives.Contains(artifact.Archive) &&
                outer.Keys.All(n => !n.EndsWith(".zip", StringComparison.OrdinalIgnoreCase) || archives.Contains(n)),
                "Incorrect package inventory in receipt.");
            var files = CheckFiles(manifest.GetProperty("files"), "path", inner);
            Wire.Require(files.Count > 0 && !files.Contains(artifact.Catalog) && files.Count + 1 == inner.Count,
                "Incomplete package catalog.");
        }
        catch (Exception e) when (e is KeyNotFoundException or InvalidOperationException or FormatException or JsonException)
        { throw new InvalidDataException("Malformed artifact catalog or receipt."); }
        return new(meta.Id, meta.Digest, archive.Hash, catalog.Hash, receipt.Hash);
    }

    static HashSet<string> CheckFiles(JsonElement rows, string key, Dictionary<string, Member> contents)
    {
        HashSet<string> files = new(StringComparer.Ordinal);
        foreach (var item in rows.EnumerateArray())
        {
            var name = item.GetProperty(key).GetString();
            Wire.Require(name != null && files.Add(name) && contents.TryGetValue(name, out var member) &&
                member.Hash == item.GetProperty("sha256").GetString() && member.Size == item.GetProperty("size").GetInt64(),
                "Mismatched file in artifact inventory.");
        }
        return files;
    }

    // Bound the directory count before ZipArchive allocates entries, including
    // the ZIP64 end record emitted by streaming Actions archive producers.
    static int EntryCount(ReadOnlySpan<byte> bytes)
    {
        Wire.Require(bytes.Length >= 22 && bytes.StartsWith("PK\u0003\u0004"u8) &&
            bytes[^22..].StartsWith("PK\u0005\u0006"u8) && BinaryPrimitives.ReadUInt16LittleEndian(bytes[^2..]) == 0,
            "Invalid Actions ZIP envelope.");
        ulong count = BinaryPrimitives.ReadUInt16LittleEndian(bytes[^12..]);
        ulong size = BinaryPrimitives.ReadUInt32LittleEndian(bytes[^10..]);
        ulong offset = BinaryPrimitives.ReadUInt32LittleEndian(bytes[^6..]);
        int end = bytes.Length - 22;
        if (count == ushort.MaxValue || size == uint.MaxValue || offset == uint.MaxValue)
        {
            Wire.Require(bytes.Length >= 98 && bytes[^42..].StartsWith("PK\u0006\u0007"u8) &&
                bytes[^98..].StartsWith("PK\u0006\u0006"u8) &&
                BinaryPrimitives.ReadUInt64LittleEndian(bytes[^34..]) == (ulong)bytes.Length - 98,
                "Invalid ZIP64 directory.");
            count = BinaryPrimitives.ReadUInt64LittleEndian(bytes[^66..]);
            size = BinaryPrimitives.ReadUInt64LittleEndian(bytes[^58..]);
            offset = BinaryPrimitives.ReadUInt64LittleEndian(bytes[^50..]);
            end -= 76;
        }
        Wire.Require(count is > 0 and <= MaxEntries && size <= (ulong)end && offset == (ulong)end - size,
            "Invalid or oversized ZIP directory.");
        // Do not let a forged entry count hide extra records. Check the raw
        // local names too, before a reader can normalize them for extraction.
        int pos = (int)offset;
        for (int i = 0; i < (int)count; i++)
        {
            Wire.Require(pos <= end - 46 && bytes[pos..].StartsWith("PK\u0001\u0002"u8), "Invalid ZIP directory entry.");
            var header = bytes[pos..];
            int nameSize = BinaryPrimitives.ReadUInt16LittleEndian(header[28..]);
            uint local = BinaryPrimitives.ReadUInt32LittleEndian(header[42..]);
            Wire.Require(nameSize is > 0 and <= 512 && pos + 46 + nameSize <= end &&
                BinaryPrimitives.ReadUInt16LittleEndian(header[10..]) is 0 or 8 &&
                (ulong)local + 30 + (ulong)nameSize <= offset, "Invalid ZIP entry metadata.");
            var file = bytes[(int)local..];
            Wire.Require(file.StartsWith("PK\u0003\u0004"u8) && file[6..10].SequenceEqual(header[8..12]) &&
                BinaryPrimitives.ReadUInt16LittleEndian(file[26..]) == nameSize &&
                file.Slice(30, nameSize).SequenceEqual(header.Slice(46, nameSize)), "ZIP entry headers disagree.");
            pos += 46 + nameSize + BinaryPrimitives.ReadUInt16LittleEndian(header[30..]) +
                BinaryPrimitives.ReadUInt16LittleEndian(header[32..]);
        }
        Wire.Require(pos == end, "Incomplete ZIP directory.");
        return (int)count;
    }

    static Dictionary<string, Member> Inspect(byte[] bytes, string document, string? package, CancellationToken ct)
    {
        int count = EntryCount(bytes);
        using var zip = new ZipArchive(new MemoryStream(bytes, false), ZipArchiveMode.Read);
        Wire.Require(zip.Entries.Count == count, "ZIP directory count changed.");
        HashSet<string> paths = new(StringComparer.OrdinalIgnoreCase);
        Dictionary<string, Member> files = new(StringComparer.Ordinal);
        long remaining = 2 * MaxArchive;
        foreach (var entry in zip.Entries)
        {
            ct.ThrowIfCancellationRequested();
            var name = entry.FullName;
            Wire.Require(SafePath(name) && paths.Add(name) && !entry.IsEncrypted &&
                (entry.ExternalAttributes & 0x410) == 0 && ((entry.ExternalAttributes >> 16) & 0xf000) is 0 or 0x8000 &&
                entry.Length is >= 0 and <= MaxArchive && (remaining -= entry.Length) >= 0 &&
                (name != document && (name != package || name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) ||
                    entry.Length <= MaxDocument), "Unsafe or oversized ZIP entry.");
            using var reader = entry.Open();
            var data = new byte[(int)entry.Length];
            try { reader.ReadExactlyAsync(data, ct).AsTask().GetAwaiter().GetResult(); }
            catch (EndOfStreamException) { throw new InvalidDataException("Truncated ZIP member."); }
            Wire.Require(reader.ReadByte() == -1, "ZIP member exceeds its declared length.");
            files.Add(name, new(entry.Length, Wire.Sha(data), name == document || name == package ? data : []));
        }
        foreach (var name in paths)
            for (int i = name.IndexOf('/'); i >= 0; i = name.IndexOf('/', i + 1))
                Wire.Require(!paths.Contains(name[..i]), "ZIP file conflicts with a directory.");
        Wire.Require(files.ContainsKey(document) && (package == null || files.ContainsKey(package)),
            "Missing required artifact entry.");
        return files;
    }
}
