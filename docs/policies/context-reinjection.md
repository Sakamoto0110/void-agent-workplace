# Context reinjection for existing conversations

**Document ID:** context-reinjection
**Revision:** 1
**Scope:** VAW documentation pilot, [R05](../ROADMAP.md#documentation-policy)
**Effective:** 2026-12-20

## Resume in place

Resume the task in the selected conversation. Preserve its history, pending
work and original checkpoints. Switching between Codex and Claude, reaching
a quota window, compaction or a long absence does not require a cold start.
Never create, reset or restart a conversation to refresh task context.

A complete update can restore all eight task fields in that same conversation.
If the selected conversation is unavailable, report the interruption. Never
substitute another chat, reopen a pairing or send a message on that basis.
Runtime version incompatibilities follow the separate
[installation transition rules](../agent-transition.md#fresh-and-existing-sessions).

## Decide what to reuse

Retrieval finds evidence. Reinjection prepares a recipient-specific update
from the current decision and reviewed task record. Delivery requires its own
authorization. A Bridge connection, delivery receipt or file on disk cannot
confirm which facts a recipient still holds.

1. Resolve current access, the selected installation and project or workspace,
   client and conversation. Use the profile's documentation configuration.
   Apply the [source boundary](documentation-search.md) before reading.
2. Verify the guide identity, section, revision and digest. Validate the
   [task record](../../schemas/documentation/agent-handoff.schema.json) with
   its declared reader. Treat the record as context. It grants no permissions.
3. Bind any confirmation to the same root, configuration, installation, scope,
   client, conversation, decision ID, source, revision, digest and task ID.
   Only accept a positive task revision up to the current revision. Compare
   each confirmed field's digest with its current value.
4. Always include the current decision reference, task identity and revision.
   Include **scope, constraints, open questions and the recipient's next action**
   every time. Select only the intended recipient's assignment.
5. Recheck access and recipient identity before returning the update. If
   either changes during preparation, discard the result.

| Condition | Required outcome |
| --- | --- |
| The recipient confirms one or more unchanged fields | Return a delta. List the reused fields. Only goal, decision text, completed work and evidence may be omitted. |
| No usable confirmation, changed decision or different authorized recipient | Return a complete update to the selected conversation. Revalidate all eight fields. |
| The recipient can no longer reconstruct an omitted field | Withdraw that field's confirmation and prepare the update again. |
| The guide is current but the record is stale, malformed or lacks a supported reader | Withhold the packet and offer. Point to the current guide and identify what needs review. |
| Access is denied or the guide cannot be verified | Stop. Never fall back to a cached packet or a different scope. |

An offer describes field digests available for confirmation. Only the
recipient can confirm retained fields. After compaction, reuse only what the
recipient can still verify. Never infer retention from elapsed time.

## Qualification in existing conversations

Use the [participant exercise](../context-reinjection.md#try-the-human-route)
on the same VAW revision. Keep both conversations intact. A separate experiment
with empty sessions is optional and outside the acceptance criteria.

| Check | Evidence required for acceptance |
| --- | --- |
| T10 discovery | A person can complete the guide unaided. Each client independently resolves the configured directory, scope, decision ID, revision and source. All three agree. |
| T11 Codex to Claude | Claude reconstructs the eight fields, identifies its own next action and preserves the evidence gap. |
| T11 Claude to Codex | Repeat with the roles reversed after changing one progress field. Codex must use the updated value and its own assignment. |
| Both directions | Compare the complete packet and the update for the same recipient and task state. Keep a local reference packet so the comparison does not prime the receiving conversation. Confirm equivalent task accuracy and lower measured context cost. |
| Failure handling | Exercise stale and revoked inputs on disposable copies. Verify that no previous offer can restore access. |

For this exercise the first correct action is to report current listening
as unknown when no recent authorized observation is supplied. Preserve the
scope and missing evidence. The exercise requires no live Bridge action.

Record direction, tested revision, source agreement, field equivalence,
first action, outcome and gaps. Use [T13](../TODO.md#measure-research-usage)
for comparable token counts, tool calls, decoding time and time to the first
correct action. Keep local payload counts separate from client usage. Mark
missing comparisons inconclusive. Record no private messages or invitation
codes in telemetry.

The [laboratory results](../context-reinjection.md#evidence-and-limits)
qualify the local preparation path only. Keep T10 and T11 open until their
respective live evidence exists. Adoption outside VAW is a separate decision.
