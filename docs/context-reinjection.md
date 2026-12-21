# Resume a VAW task in an existing conversation

A saved conversation can retain part of a task while the project advances.
The VAW laboratory checks which parts still match. It prepares a context
update in memory. It never starts an agent, sends a message, opens Bridge
storage or writes a checkpoint.

The [reinjection policy](policies/context-reinjection.md) defines what can be
reused and how to qualify both directions without a cold start.

## Try the human route

Use this fictional **Pairings** panel and the [status table](bridge-listening.md#read-the-participant-status).
No installation, terminal or chat is needed. Both rows show the same two
saved chats in the same open pairing.

**Harbor workspace · Pair 27 · Map and Editor**

| Observed | Codex · Map review | Claude · Map preview |
| --- | --- | --- |
| 09:00:00 | Listening | Listening |
| 09:00:04 | Listening | Paired only |

At 09:00:04, which chat had an active wait? Did the pairing close?
What can you say at 09:05 if the panel has stopped refreshing?

<details>
<summary>Check your answer</summary>

At 09:00:04 Setup observed a wait for Codex. Claude was still paired.
The panel cannot tell you why its wait ended. At 09:05 the last observation
is five minutes old. Current listening is unknown for both chats. A fresh
observation of this same pair and its participants would answer the question.

</details>

### Optional checks for maintainers

From the repository root in PowerShell 7, verify the document and the
separate handoff example used by the agents.

```powershell
./tools/documentation/Resolve-Pilot.ps1 -RepositoryPath .
./tests/ContextReuse.Tests.ps1
```

Expect `vaw::bridge-listening`, revision 1 and a current handoff at this
revision. The test checks both recipient routes using a disposable fixture.
Neither command queries live participants. The agent handoff deliberately
contains no observation, so both clients should report **unknown**.

If the reader reports a stale or unavailable handoff, return to the current
guide. Check the selected profile, directory, reader and decision revision.
Regenerate a handoff only after reviewing its work context. If the guide
itself fails identity checks, stop and report the missing source.

For a real observation, select the installed project or workspace in Setup
and follow [Check the evidence](bridge-listening.md#check-the-evidence).
An unregistered checkout has no installation panel. Starting
`Vaw.Bridge.exe` with a client role starts a server that expects MCP
messages on standard input. Its runtime directory selects the VAW instance.
It does not select a participant or print an inventory.

## Why reinjection is separate

The original operating pattern alternated clients when each five-hour window
ended. A returning conversation could be weeks behind, with some of the work
already present as project files. A recipient may need one new decision or
assignment instead of a full introduction. Historical quota estimates are
owner recollections and do not serve as benchmark results.

Retrieval locates and verifies evidence. Reinjection prepares the context
for one existing recipient. Delivery and confirmation are separate steps.
The pilot reads a reviewed handoff directly, so reinjection does not require
a new search. A Bridge invite, pairing, wait or delivery acknowledgement
cannot establish retained knowledge.

## Policy for the VAW pilot

| Family and audience | Authority and discovery | Recheck and conflict rule |
| --- | --- | --- |
| Contract or decision for both audiences | Use the scoped contract for behavior and the decision record for its rationale. | Recheck after an interface or policy change. Expose conflicts before using an extract. |
| Human guide | The [configured guide](checkdocs.json) owns the participant label definitions. A recent observation owns live state. | Update on a label or lifecycle change. A stale observation leaves live state unknown. |
| Agent context | Use only the declared directory, file and reader in the selected configuration. The [handoff](agent/bridge-listening.json) owns task progress only. | Recheck the source, revision, section and normalized digest on each read. Discard a mismatched record. |
| Profile and scope | Both [Codex](../adapters/codex/skills/void-documentation/SKILL.md) and [Claude](../adapters/claude/skills/void-documentation/SKILL.md) use the resolved profile's `authority.documentationTrackingConfiguration`. | Recheck access on a move, owner change or revocation. A missing binding cannot select a different project. |
| Schemas and templates | The [configuration schema](../schemas/documentation/checkdocs.schema.json) declares discovery. The [record schema](../schemas/documentation/agent-handoff.schema.json) defines fields. The [shared decision](adr/shared-documentation.md) supplies the two views. | Revalidate both views after one source edit. Never approve a task by updating its digest alone. |
| Validators and evidence | [Structural checks](../contracts/documentation/scoped-documentation.md) cover links and scope. The [reader](../tools/documentation/Resolve-Pilot.ps1) verifies the selected guide and record. | Missing evidence stays explicit. A successful validator cannot establish runtime status or permission. |

The project uses `docs/checkdocs.json`. A workspace can declare a different
repository-relative configuration through the binding. The agent directory
can move and contain nested paths. Read the exact file with the declared
`json-utf8/1` reader, even without an extension. Never scan a directory or
guess a reader from a filename. Indexing has its own explicit source list.
This pilot makes no changes to installed profiles or adapter packages.

## Prepare an update

[Get-Reinjection.ps1](../tools/documentation/Get-Reinjection.ps1) takes a
trusted access resolver, a repository root and optional confirmed field
digests. The host supplies current access and recipient identity separately
from the content. The test uses synthetic bindings. No production resolver
or persistent confirmation store is installed.

For example, Claude returns to a workspace after Codex has updated the
progress record. Claude confirms it still has the current decision text
and goal. VAW can omit those two fields and send the other six, including
the updated progress and Claude's own assignment. If Claude cannot verify
either field, the complete eight-field packet goes to that same conversation.
See [the decision table](policies/context-reinjection.md#decide-what-to-reuse)
for stale sources, missing readers and revoked access.

## Evidence and limits

At `0ce850a`, [the independent checker](../tests/ContextAnswers.Tests.ps1)
compared both language routes against the contract's original lines. It
rejected a changed instruction, missing reporting requirement, stale
revision, extra advice and a substituted caveat. This verifies the
extractive answer. It does not evaluate unrestricted model prose.

The [two-view fixture](../tests/DocumentationPilot.Tests.ps1) exercised a
single decision edit and the stale interval between renders. The
[reuse fixture](../tests/ContextReuse.Tests.ps1) verified equivalent
reconstruction for both recipient profiles, different assignments, partial
retention, changed progress, revocation during preparation, an extensionless
record and guide fallback. In private run `VAW-05B`, each measured update
used fewer local text tokens than its corresponding complete packet.

VAW-05B used simulated recipients. The following run measured the client
exchange separately.

## Existing conversation review

On 2026-12-20, run `VAW-05D` tested revision `de5cfee` using the current
Codex conversation and an owner-selected Claude conversation resumed by
its original CLI session ID. A local relay prepared each update. Both
conversations kept their histories. No Bridge connection, active pairing,
runtime observation or installed adapter change was required.

Both clients independently located `docs/agent` through the VAW project
configuration and agreed on scope `vaw`, decision `vaw::bridge-listening`,
revision 1, source section and evidence pointer. Claude read only the
configuration, guide and declared record. The host verified the digest.
The [earlier human review](research-pilot.md#owner-review) confirmed the
ID and revision. The owner later explained how they checked the actual
scope in the [human verification](#human-verification).

| Direction | Reused | Delivered | Result |
| --- | ---: | ---: | --- |
| Codex to Claude | 4 | 4 | Seven fields matched exactly. Claude restated the decision correctly, including the limits of the observation. |
| Claude to Codex | 3 | 5 | Claude returned a new progress statement. Codex used that statement and retained the correct scope, evidence gap and next action. |

The relay changed only `completed` and incremented the task revision in a
disposable copy. The decision stayed at revision 1. The reference packet
for each direction stayed local. Reconstructing from the retained fields
and the update reproduced all eight reference fields exactly. Both clients
reported current listening as unknown without a recent authorized observation.
The real task used the same next action for both clients. Different assignments
and denied access were checked separately in the reuse fixture.

An offline replay on 2026-12-20 matched both update digests to the private
`VAW-05D` comparison record. Each update carried scope, constraints, open
questions and the next action. Each reconstructed packet matched all eight
reference fields. The return update carried Claude's revised progress
instead of reusing the earlier value. This replay used no new client turns.

The private T13 dashboard and comparison record distinguish the following
measurements.

- **Packet size.** Both updates used fewer locally counted tokens than their
  respective complete packets. Counts cover the serialized packet, including
  references. The delivery prompt and conversation history have separate costs.
- **Client activity.** Claude used three reads for discovery and no tools for
  reconstruction. Codex needed no further tool after receiving the return
  packet. The Claude interval spans CLI startup through the correct response
  and exit. The Codex interval spans packet availability through the first
  recorded correct response. These intervals cannot rank client speed.
- **Decoding.** A local replay measured JSON parsing and field reconstruction
  over five warm batches of 500 iterations. Model decoding time was unavailable.
- **Quota.** Resuming Claude wrote substantial existing history into its
  prompt cache. The second call mostly reused that cache. The smaller update
  alone cannot establish an account quota saving. The run did not prime either
  conversation with a second, full-packet model call.

## Human verification

On 2026-12-20 the owner explained that they had followed the guide to the
Bridge tool and run it at the VAW repository root. They reported no output.
They had independently chosen where to look for runtime evidence after
finding that the handoff supplied no current observation.

A separate read-only check of the local Bridge inventory at `48a2a64`
found zero scope registrations, zero pairings and zero listeners associated
with an enabled pairing at that root. This confirms the absence of a VAW
pairing at check time. Silence from a process alone cannot establish that.

The owner clarified that they had started another MCP server because the
VAW root had no installation panel. The inventory result came from the
agent's separate check. The [review correction](HISTORY.md#vaw-h01)
reopened the independent human exercise in T10. The owner already knew how to
read the panel. The revised [example](#try-the-human-route) lets a new reader
verify a change in listening state and a stale observation on the page.
Two independent agent readers at `4dc816e` saw the exercise and linked
guide without the answer key. Both identified the Codex wait, the saved
Claude chat and the lack of a current observation at 09:05. A separate
read that exposed the answer key was excluded. This checks readability
for agents. Independent human use of the revised example remains unverified.
The two T11 conversations correctly preserved the missing observation.

## T10 decision

On 2026-12-20 the owner closed VAW-T10 after reviewing the evidence at
`07bdbd9`. The owner had confirmed the guide identity and revision, used
the Bridge panel to track a pending request through acknowledgement, and
reported using the Bridge to reconcile project documentation. Both clients
independently located the same decision. The revised exercise also passed
the two agent readings described above.

The owner accepted this evidence without requiring another human exercise.
The review does not establish how a first-time reader would perform.
This decision applies to the VAW pilot only. It leaves the original
[correction](HISTORY.md#vaw-h01) and the general
[qualification criteria](policies/context-reinjection.md#qualification-in-existing-conversations)
intact.
