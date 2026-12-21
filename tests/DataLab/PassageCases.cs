namespace Vaw.Data;

public static class PassageCases
{
    public static void Run()
    {
        foreach (string kind in new[] { "doc", "contract", "policy", "adr", "schema", "handoff" })
            Require(!Passages.Extract(kind, "\uFEFF\r\n \t").Any(), "Blank source created a passage.");

        string pass = """
            ## Checkout
            Verdict: pass. Requirement: bridge_connect(Workspace::Id).
            Evidence: [run](pass.md#trace). Gaps: none.
            Excludes: publishing. Supersedes: [previous](../old.md).
            """.ReplaceLineEndings("\n");
        string partial = """
            ## Checkout
            Verdict: partial. Requirement: deployment/1.
            Evidence: [run](<partial run.md> "result"). Gaps: Linux.
            Excludes: installation. Superseded by: [retry](review.md#retry).
            """.ReplaceLineEndings("\n");
        string current = $"# Validation\n**Lifecycle:** current\n\n{pass}\n\n{partial}";
        foreach (string kind in new[] { "doc", "contract", "policy", "adr" })
        {
            var entries = Passages.Extract(kind, current.ReplaceLineEndings("\r\n")).ToArray();
            Require(entries.Length == 3 && entries[0].EndLine == 2 && !entries[0].Text.Contains("Verdict"),
                "A record's verdict escaped into document metadata.");
            Require(entries[1] is { Anchor: "checkout", StartLine: 4, EndLine: 7 } &&
                entries[1].Text == pass &&
                entries[1].Links.SequenceEqual(["pass.md#trace", "../old.md"]), "Lost pass evidence or exclusions.");
            Require(entries[2] is { Heading: "Checkout", Anchor: "checkout-1", StartLine: 9, EndLine: 12 } &&
                entries[2].Text == partial &&
                entries[2].Links.SequenceEqual(["partial run.md", "review.md#retry"]), "Lost partial verdict boundary.");
        }

        var sections = Passages.Extract("doc", """
            Preamble
            ## [Bridge](guide.md) status! ##
            ````md
            ```
            # Example
            [fake](example.md)
            ````
              ~~~
            # Another example
            ~~~~
            `[fake](inline.md)` [real](../actual.md)
            [ref]: <relative file.md>
            ## Bridge Status-1
            ## Bridge status
            ## !!!
            ## ???
            """).ToArray();
        Require(sections.Select(p => p.Anchor).SequenceEqual([
            "section", "bridge-status", "bridge-status-1", "bridge-status-2", "section-1", "section-2"
        ]), "Heading collision or fenced heading.");
        Require(sections[1].Links.SequenceEqual(["guide.md", "../actual.md", "relative file.md"]) &&
            sections[1].Text.Contains("# Example"), "Fenced text or link handling.");

        const string schema = """
            {
              "title": "çãó",
              "$defs": {
                "ciWaitSeconds": { "type": "integer", "maximum": 86400 },
                "a/b~c": {
                  "$ref": "#/$defs/ciWaitSeconds"
                }
              },
              "properties": { "": { "const": "deployment/1" } },
              "allOf": [{ "type": "integer" }, { "type": "integer" }]
            }
            """;
        var fields = Passages.Extract("schema", schema.ReplaceLineEndings("\r\n")).ToDictionary(p => p.Anchor);
        Require(fields.Count == 6 && fields["/$defs/ciWaitSeconds"] is
            { Heading: "/$defs/ciWaitSeconds", StartLine: 4, EndLine: 4 } &&
            fields["/$defs/ciWaitSeconds"].Text.Contains("86400"), "Schema declaration or location lost.");
        Require(fields["/$defs/a~1b~0c"] is { StartLine: 5, EndLine: 7 } reference &&
            reference.Links.SequenceEqual(["#/$defs/ciWaitSeconds"]) &&
            fields["/properties/"].Text.Contains("deployment/1") &&
            fields["/allOf/0"].Text == fields["/allOf/1"].Text, "Escaped or repeated schema location lost.");
        Require(Passages.Extract("schema", "\n  true").Single() is
            { Heading: "", Anchor: "", Text: "true", StartLine: 2, EndLine: 2 }, "Incorrect RFC 6901 root pointer.");
        Require(Passages.Extract("schema", """{"list":{"items":{"properties":{"count":{"minimum":1}}}}}""")
            .Single().Anchor == "/list/items/properties/count", "Nested schema map lost.");

        var handoff = Passages.Extract("handoff", """
            {
              "decision": { "id": "vaw::status", "source": "guide.md#status" },
              "evidence": "guide.md#check",
              "records": [
                { "verdict": "pass", "exclusions": ["live"] },
                { "verdict": "partial", "gaps": ["observations"], "supersedes": "old" }
              ]
            }
            """).ToDictionary(p => p.Anchor);
        Require(handoff.Count == 4 && handoff["/decision"].Links.SequenceEqual(["guide.md#status"]) &&
            handoff["/evidence"].Links.SequenceEqual(["guide.md#check"]) &&
            handoff["/records/0"].Text.Contains("live") && handoff["/records/1"].Text.Contains("observations") &&
            handoff["/records/1"].Text.Contains("supersedes"), "Decision or evidence records merged.");

        string many = string.Join(',', Enumerable.Range(0, 2000));
        var large = Passages.Extract("schema", """{"large":{"enum":[VALUES],"type":"integer"}}""".Replace("VALUES", many));
        Require(large.Select(p => p.Anchor).SequenceEqual(["/large/enum", "/large/type"]), "Unbounded enum expansion.");
        string oversized = "[" + string.Join(',', Enumerable.Repeat("{}", 16_385)) + "]";
        foreach (string invalid in new[] { """{"valid":1,"nested":{"a":0,"\u0061":1}}""", """{"a":}""", oversized })
        {
            try { Passages.Extract("schema", invalid).ToArray(); }
            catch (InvalidDataException) { continue; }
            throw new InvalidOperationException("Accepted malformed, ambiguous or oversized JSON projection.");
        }
    }

    private static void Require(bool ok, string message)
    {
        if (!ok) throw new InvalidOperationException(message);
    }
}
