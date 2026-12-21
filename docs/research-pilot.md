# VAW 01 · First review

[Roadmap](ROADMAP.md#review-pauses) · [Tasks](TODO.md)

On 2026-12-20, four suites passed in an isolated archive of
`ffe6215a5ec3a70b944325bba39ebcea3a474801` on Windows with PowerShell 7.6.9.
All four passed again at `0661346` after moving the totals above the history
and fixing resume when the optional legend was absent. The plan started at
`c6ad49f`. No live installation, registration, database
or Bridge session participated. One explicitly selected Codex turn supplied
usage metadata. The guide and storage proposal apply to VAW only.

## Measurements

T13 has a working [offline replay](../tools/README.md#replay-the-vaw-documentation-question).
Open `research/runs/telemetry.html` in the original checkout and select
`VAW-01`. It contains seven text measurements and four timed test operations.
The files `integration.json` and `review.json` in `research/runs/VAW-01/` hold the test results for
the two revisions. Keep these private files outside Git. A fresh checkout
can reproduce the method with the public example.

The replay used the owner's earlier Portuguese request about chat scope and
listening. It counted the submitted text, the configured English question,
the current handoff, the decision, the additional evidence instructions,
the assembled lookup and a visible answer. No attachment was included.
The local tokenizer was `o200k_base` with tiktoken 0.12.0. The assembled
lookup includes the handoff and both passages once. The evidence passage
explains which observation to request. It supplies no participant state.

The separate Codex panel measures the parent implementation turn, including
repeated context. Its input already includes cached tokens. A partial reading
ends at the most recent observed counter. This client sample supplies no
per-request IDs, per-step billing, model identifier or separate totals for
the independent readers. Leave those fields unallocated. No cost reduction
can be inferred from this example.

The fixtures covered retries, duplicate events, interrupted writes, missing
counters, reset detection, stale observations, a resumed report and a run
without a tokenizer. Distinct calls reconciled with supplied totals. Missing
values stayed empty. The private report was checked for text leakage. The
browser kept the operation list across a one-minute reload and made no
network requests. The report fit 375, 730 and 1120 pixel widths. Manual
refresh preserved pause. A fixture showed identical totals with individual
requests alone and with the corresponding turn aggregate.

## Documentation

T14 uses [project discovery](checkdocs.json) for both audiences. A fresh
agent received an isolated root, the configuration entry point and a question.
It found [the guide](bridge-listening.md#read-the-participant-status) and
[the handoff](agent/bridge-listening.json), verified the guide digest and
identified `vaw::bridge-listening`, revision 1. It distinguished a saved chat
from a reported wait and kept the current listener unknown. Its next check
was to match a recent authorized observation to the same installation,
pairing, repositories, participant and time.

The reader retained the guide and discarded the handoff after a version
change, an unversioned edit or malformed context. Moving the configured
directory and changing line endings preserved valid references. A missing
decision identity stopped resolution. These checks exercise one explicit
route. They do not measure general search quality.

**Original human exercise.** Starting with the project configuration,
locate the document ID and revision, explain a saved chat with no active wait
and identify the missing evidence for a claim about current listening.
The [owner review](#owner-review) records what the reader found.

| Proposed indexing rule | First VAW scope |
| --- | --- |
| Include text | The declared human decision and the current, verified agent handoff. The guide owns label meaning. |
| Keep a pointer | Implementation references, legacy navigation and the location of time-sensitive observations. Authorize access again before expanding. |
| Exclude by default | Undeclared sources, stale handoffs, chat bodies, raw exports, private measurements, build outputs, caches and dependency copies. |

### Shared decision rehearsal

After Block 3, the [pilot test](../tests/DocumentationPilot.Tests.ps1)
exercised the [approved design](ROADMAP.md#documentation-policy) in a
disposable copy. The [fixture schema](../tests/fixtures/documentation-pilot/participant-status.schema.json)
requires one decision ID, revision and all three participant labels.
The test reads the current table into one record and verifies that the
human view reproduces the original guide. A single change to the record
updates both the Markdown table and the compact agent record.

Between writes, the reader withheld the previous handoff and returned the
updated guide. After the second write, the two views agreed. Removing a
required label prevented rendering either view. The saved guide and handoff
remain unchanged. The test covers a single decision family and uses
synthetic task context. It cannot approve new agent instructions, establish
live listening or select additional sources for indexing.

The local VAW-04A run records these checks under `research/runs/`. A fresh
agent independently verified the configured source, heading and normalized
digest. The human discovery check remains separate.

### Owner review

On 2026-12-20 the owner located `vaw::bridge-listening`, confirmed revision
1 and distinguished a saved pairing from current listening. The initial
interpretation assumed both chats had joined. The label applies separately
to each participant. The owner delegated the remaining evidence rule.
Record the participant as listening only when a recent authorized observation
for the same installation, pairing, scope, role and chat shows an active wait.
Missing or stale evidence leaves current listening unknown. No live check ran.

The agent compared both routes and the VAW-04A checks before starting the
index. The owner approved declared VAW documentation, contracts, ADRs,
schemas and public policies, including verified current handoffs. Code,
legacy guides and live state are references only. The exclusions above
remain in effect. Other installations require separate authorization.

## Storage

T01 defines a [durable installation identity](bridge-storage-boundary.md).
The source inventory matched 15 live tables and five export projections.
Twenty-nine in-memory cases exercised a four-member workspace and a
standalone project sharing a repository name. A verified move kept its ID.
A new installation at the old path rejected the retained store. Revoked
membership, policy denials and stale mappings blocked selection.

This establishes the proposed routing rule. T02 must prove the physical
SQLite boundary and delivery on copies. Before T03, review who prunes
retained data after ordinary uninstall and how long the global audit lasts.

## Reproduce the checks

From a clean copy of the reviewed revision, run these tests in PowerShell.

```powershell
./tests/ResearchReport.Tests.ps1
./tests/CodexUsage.Tests.ps1
./tests/DocumentationPilot.Tests.ps1
./tests/BridgeStorageBoundary.Tests.ps1
```

The owner authorized [isolated local collection](bridge-storage-rehearsal.md).
The [owner review](#owner-review) covers the human route and scope for VAW.
Live migration, adoption by consumers and publication require separate decisions.
