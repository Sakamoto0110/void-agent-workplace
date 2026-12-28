using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Vaw.Data;

public sealed record DocumentPassage(string Heading, string Anchor, int StartLine, int EndLine,
    string Text, string[] Links);

// Pure extraction. Links are source references, never requests to open or resolve another file.
public static class Passages
{
    public static IEnumerable<DocumentPassage> Extract(string kind, string text)
    {
        text = text.TrimStart('\uFEFF').Replace("\r\n", "\n").Replace('\r', '\n');
        if (string.IsNullOrWhiteSpace(text)) return [];
        return kind switch
        {
            "doc" or "contract" or "policy" or "adr" => Markdown(text),
            "schema" or "handoff" => Json(text, kind == "schema"),
            _ => throw new InvalidDataException("Unknown documentation type.")
        };
    }

    // Follow the heading, fence and link conventions of the scoped documentation checker.
    private static readonly Regex Fence = new(@"^ {0,3}(`{3,}|~{3,})(.*)$", RegexOptions.NonBacktracking);
    private static readonly Regex Title = new(@"^ {0,3}#{1,6}[ \t]+(.+?)\s*$", RegexOptions.NonBacktracking);
    private static readonly Regex Code = new(@"`[^`]*`", RegexOptions.NonBacktracking);
    private const string Target = @"(?:<(?<path>[^>]+)>|(?<path>[^\s)>]+))";
    private static readonly Regex Link = new(
        $"""\]\({Target}(?:\s+"[^"]*")?\)|^\s*\[[^\]]+\]:\s*{Target}""", RegexOptions.NonBacktracking);

    internal static bool InFence(string line, ref string fence)
    {
        var marker = Fence.Match(line);
        if (marker.Success)
        {
            string run = marker.Groups[1].Value, suffix = marker.Groups[2].Value;
            if (fence.Length == 0)
            {
                if (run[0] != '`' || !suffix.Contains('`')) fence = run;
            }
            else if (run.StartsWith(fence, StringComparison.Ordinal) && string.IsNullOrWhiteSpace(suffix))
            {
                fence = "";
                return true;
            }
        }
        return fence.Length != 0;
    }

    private static IEnumerable<DocumentPassage> Markdown(string text)
    {
        string[] lines = text.Split('\n');
        var anchors = new Dictionary<string, int>(StringComparer.Ordinal);
        var links = new List<string>();
        string heading = "", fence = "";
        int start = 0;
        for (int i = 0; i < lines.Length; i++)
        {
            string line = lines[i];
            if (InFence(line, ref fence)) continue;

            var title = Title.Match(line);
            if (title.Success)
            {
                if (Section(i) is { } previous) yield return previous;
                start = i;
                heading = Regex.Replace(title.Groups[1].Value, @"[ \t]+#+$", "", RegexOptions.NonBacktracking).Trim();
                links.Clear();
            }
            if (line.Contains(']'))
                foreach (Match link in Link.Matches(Code.Replace(line, ""))) links.Add(link.Groups["path"].Value);
        }
        if (Section(lines.Length) is { } last) yield return last;

        DocumentPassage? Section(int end)
        {
            while (start < end && string.IsNullOrWhiteSpace(lines[start])) start++;
            while (start < end && string.IsNullOrWhiteSpace(lines[end - 1])) end--;
            if (start == end) return null;

            // A section owns its whole record, including gaps, exclusions and supersession.
            string label = Regex.Replace(heading, @"\[([^\]]+)\]\([^)]+\)", "$1", RegexOptions.NonBacktracking);
            string slug = Regex.Replace(label.ToLowerInvariant(), @"[^\w\- ]", "").Replace(' ', '-');
            if (slug.Length == 0) slug = "section";
            string anchor = slug;
            while (!anchors.TryAdd(anchor, 0)) anchor = slug + "-" + ++anchors[slug];
            return new(heading, anchor, start + 1, end, string.Join("\n", lines, start, end - start),
                links.Distinct(StringComparer.Ordinal).ToArray());
        }
    }

    private static List<DocumentPassage> Json(string text, bool schema)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(text);
        var result = new List<DocumentPassage>();
        int offset = 0, line = 1;
        int pointerBudget = 8 * 1024 * 1024;
        try
        {
            // Validate the entire tree, including keys inside compact records. The token
            // cursor provides exact source offsets even for repeated or escaped values.
            using var document = JsonDocument.Parse(bytes, new JsonDocumentOptions { AllowDuplicateProperties = false });
            var reader = new Utf8JsonReader(bytes);
            reader.Read();
            Visit(ref reader, document.RootElement, "", "", (int)reader.TokenStartIndex);
            return result;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("Invalid JSON document or duplicate property.");
        }

        int Line(int position)
        {
            line += bytes.AsSpan(offset, position - offset).Count((byte)'\n');
            offset = position;
            return line;
        }

        void Visit(ref Utf8JsonReader reader, JsonElement node, string key, string pointer, int start)
        {
            // Even a small file can contain millions of tiny records or repeat an
            // unusually long ancestor name. Reject the whole projection on overflow.
            pointerBudget -= pointer.Length;
            if (pointerBudget < 0 || result.Count >= 16_384)
                throw new InvalidDataException("JSON passage expansion exceeds the laboratory limit.");

            if (node.ValueKind == JsonValueKind.Object && node.GetPropertyCount() != 0 &&
                (pointer.Length == 0 || (schema && (IsMap(key) || ExpandSchema(reader)))))
            {
                foreach (var property in node.EnumerateObject())
                {
                    reader.Read();
                    int position = (int)reader.TokenStartIndex;
                    reader.Read();
                    string name = property.Name;
                    string token = name.Replace("~", "~0").Replace("/", "~1");
                    Visit(ref reader, property.Value, name, pointer + "/" + token, position);
                }
                reader.Read();
                return;
            }
            if (node.ValueKind == JsonValueKind.Array && node.GetArrayLength() != 0 &&
                (pointer.Length == 0 || node.EnumerateArray().Any(item => item.ValueKind is JsonValueKind.Object or JsonValueKind.Array)))
            {
                int index = 0;
                foreach (var item in node.EnumerateArray())
                {
                    reader.Read();
                    string token = (index++).ToString(CultureInfo.InvariantCulture);
                    Visit(ref reader, item, "", pointer + "/" + token, (int)reader.TokenStartIndex);
                }
                reader.Read();
                return;
            }
            reader.Skip();
            int end = (int)reader.BytesConsumed;
            result.Add(new(pointer, pointer, Line(start), Line(end), Encoding.UTF8.GetString(bytes, start, end - start),
                References(node, key).Distinct(StringComparer.Ordinal).ToArray()));
        }
    }

    private static bool IsMap(string key) =>
        key is "$defs" or "definitions" or "properties" or "patternProperties" or "dependentSchemas";

    // Keep each small schema constraint together, splitting at named maps (even below
    // items or conditionals). Never copy whole parent trees into each descendant.
    private static bool ExpandSchema(Utf8JsonReader probe)
    {
        long start = probe.TokenStartIndex;
        int depth = probe.CurrentDepth;
        while (probe.Read() && probe.CurrentDepth > depth)
            if (probe.BytesConsumed - start > 2048 ||
                (probe.TokenType == JsonTokenType.PropertyName && IsMap(probe.GetString()!))) return true;
        return false;
    }

    private static IEnumerable<string> References(JsonElement value, string key)
    {
        switch (value.ValueKind)
        {
            case JsonValueKind.String when key is "$ref" or "$dynamicRef" or "$schema" or "source" or "evidence":
                yield return value.GetString()!;
                break;
            case JsonValueKind.Object:
                foreach (var p in value.EnumerateObject())
                    foreach (string link in References(p.Value, p.Name)) yield return link;
                break;
            case JsonValueKind.Array:
                foreach (var item in value.EnumerateArray())
                    foreach (string link in References(item, key)) yield return link;
                break;
        }
    }
}
