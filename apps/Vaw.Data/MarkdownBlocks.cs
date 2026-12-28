using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace Vaw.Data;

internal sealed record MarkdownBlock(string Id, string Heading, int Offset, int Length, string Sha256);

// Walk the original buffer. Never infer byte coordinates from FTS passages,
// normalized source digests, character indices or platform line endings.
internal static class MarkdownBlocks
{
    private const string Identifier = @"[A-Za-z0-9][A-Za-z0-9._-]*";
    private static readonly Regex Start = new("\\A<!-- vaw:block id=\"(" + Identifier + ")\" -->\\z",
        RegexOptions.NonBacktracking);
    private static readonly Regex Reserved = new(@"\A\s*<!--\s*vaw:(?:block|end)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.NonBacktracking);
    private static readonly Regex Identity = new(@"\A\*\*(?:Record|Work) ID:\*\*(.*)\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.NonBacktracking);
    private static readonly UTF8Encoding Utf8 = new(false, true);

    internal static bool ValidId(string id) => Regex.IsMatch(id, @"\A" + Identifier + @"\z", RegexOptions.NonBacktracking);

    internal static bool Eligible(SearchSource source) =>
        source.Lifecycle == "current" && source.Kind is "doc" or "contract" or "policy" or "adr" &&
        !source.Path.Split('/').Any(p => p.Equals("templates", StringComparison.OrdinalIgnoreCase) ||
            p.Equals("template", StringComparison.OrdinalIgnoreCase)) &&
        !Regex.IsMatch(source.Path, @"(?:^|[/._-])template\.md\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    internal static List<MarkdownBlock> Parse(byte[] bytes, string key, CancellationToken token)
    {
        List<MarkdownBlock> blocks = [];
        int cursor = bytes.AsSpan().StartsWith(Encoding.UTF8.Preamble) ? Encoding.UTF8.Preamble.Length : 0;
        int start = 0, number = 0;
        string fence = "";
        string? id = null, heading = null;
        bool identified = false;
        InvalidDataException Error(string reason) => new($"Invalid document block in {key} at line {number}. {reason}");
        while (cursor < bytes.Length)
        {
            token.ThrowIfCancellationRequested();
            number++;
            int offset = cursor;
            int length = bytes.AsSpan(offset).IndexOfAny((byte)'\r', (byte)'\n');
            int end = length < 0 ? bytes.Length : offset + length;
            cursor = end;
            if (cursor < bytes.Length && bytes[cursor] == '\r') cursor++;
            if (cursor < bytes.Length && bytes[cursor] == '\n') cursor++;
            string line = Utf8.GetString(bytes, offset, end - offset);
            if (id != null && heading == null)
            {
                if (!line.StartsWith("## ", StringComparison.Ordinal) || string.IsNullOrWhiteSpace(line[3..]))
                    throw Error("Expected a level-two heading immediately after the opening marker.");
                heading = line[3..].Trim();
                continue;
            }
            if (Passages.InFence(line, ref fence)) continue;
            if (line.Trim() == "**Indexing:** exclude") return [];
            if (line == "<!-- vaw:end -->")
            {
                if (id == null || !identified) throw Error("Unexpected end marker or missing record identity.");
                var digest = Convert.ToHexString(SHA256.HashData(bytes.AsSpan(start, end - start)));
                blocks.Add(new(id, heading!, start, end - start, digest));
                id = heading = null;
                identified = false;
                continue;
            }
            if (Reserved.IsMatch(line))
            {
                var opening = Start.Match(line);
                if (id != null || !opening.Success) throw Error("Malformed or nested block marker.");
                id = opening.Groups[1].Value;
                start = offset;
                continue;
            }
            if (id == null) continue;
            if (line == "##" || line.StartsWith("## ", StringComparison.Ordinal) || line.StartsWith("##\t", StringComparison.Ordinal))
                throw Error("Unexpected second record heading.");
            var field = Identity.Match(line);
            if (!field.Success) continue;
            string value = field.Groups[1].Value;
            if (identified || value.Length == 0 || value[0] is not (' ' or '\t') || value.Trim() != id ||
                !line.StartsWith("**Record ID:**", StringComparison.Ordinal) && !line.StartsWith("**Work ID:**", StringComparison.Ordinal))
                throw Error("Malformed, duplicate or mismatched record identity.");
            identified = true;
        }
        if (id != null) throw Error("Missing closing marker.");
        return blocks;
    }
}
