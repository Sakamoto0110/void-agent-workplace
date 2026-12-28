# Documentation tracking records

Contract ID: `void.documentation-records/1`

These project-owned records describe observations, confirmed problems and
changes. They are distinct from the platform's JSON documentation-operation
envelope and from a workflow's transition history. Existing JSON record
types, producer identities and provenance retain their original semantics.

## Responsibilities

| Surface | Meaning |
|---|---|
| FINDINGS | Suspicious observations that may or may not be problems. |
| ISSUES | Confirmed problems with evidence supporting that classification. |
| CHANGELOG | A dated description of changes for human readers. |
| HISTORY | Change context and outcomes that another agent can interpret. |

A confirmed observation is not necessarily a confirmed problem. A finding
records observation, evidence and disposition separately. Do not use an
unqualified `confirmed` finding status to imply a defect. A confirmed issue
may originate directly from evidence; a preliminary finding is not mandatory.
An issue is not scheduled work until accepted into the planning hierarchy.

Findings and issues are recorded when observed or confirmed. CHANGELOG and
HISTORY consolidate changes at completed roadmap items. A task or TODO
checkbox alone does not require a change entry. A complete roadmap item may
have a linked pair of entries; producing a pair is not an automatic acceptance
action. Scope changes or corrections to a previous historical claim may also
need explicit history without pretending that another roadmap item completed.

## Ownership and identity

Module-local facts have one module owner. Cross-module facts have a project
owner, and cross-project facts have a workplace owner when that scope exists.
Other scopes link to the owner instead of duplicating an issue with an
independent status. Profiles select concrete paths; this contract does not
force a particular module tree or a record file for every folder.

Every entry has a stable record ID. A CHANGELOG/HISTORY pair shares a stable
change ID and the same work scope and minute. Each has its own record ID.
HISTORY owns technical context and closure; CHANGELOG is its concise human
description. An agent must reconcile the pair with the same underlying change,
not independently invent two accounts. Evidence details stay with their owner.

## New Markdown entries

For the optional `tracking.foundation` extension, see the
[eight-document contract](documentation-foundation.md). It adds marked
investigations, requirements and validation attempts. The original rules
below still apply to unmarked records.

Use the opt-in `tracking.version: 1` selection described in the
[planning contract](planning-and-closure.md). Record document kinds are
`findings`, `issues`, `changelog`, and `history`. The single marker
`<!-- vaw-tracking:1 -->` starts the new-format segment; each level-two heading
starts one entry. Metadata uses `**Field:** value` followed by ordinary English
prose and links. HISTORY has the same declared field meanings for every agent.

| Kind | Required fields |
|---|---|
| All | `Record ID`, `Scope` |
| Findings | `Status`, `Observation`, `Evidence`, `Disposition` |
| Issues | `Status`, `Problem`, `Evidence`, `Finding`, `Resolution` |
| Changelog | `Change ID`, `Date`, `Work`, `Summary`, `History` |
| History | `Entry kind`, `Date`, `Work`, `Summary`, `Reason`, `Evidence`, `Limitations` |

HISTORY `Entry kind` is `closure` or `correction`. A closure additionally has
`Change ID`, `Outcome: completed`, `Planning baseline` and `Acceptance`. A correction has `Corrects`
(a link to an existing record) or `Retired report` (the original report ID).
It preserves the previous claim/report and the new reason and evidence. For
new-format targets, Corrects must resolve to a selected FINDINGS, ISSUES,
CHANGELOG or HISTORY entry. It cannot target work, itself, or a correction cycle.
Legacy targets are explicit leaves declared in the selected configuration:
`tracking.legacyRecords: [{ "path": "HISTORY.md", "anchor": "old-claim",
"kind": "history" }]`. Allowed kinds are the four record kinds. The target must
exist at that anchor, outside fenced examples; a modern entry cannot be declared
legacy to bypass validation. A legacy entry may precede the adoption marker or
live in another file. Its old schema and content remain unchanged. The checker
does not infer or validate a legacy correction graph.

For
report retirement, include the receiving item, child IDs and applicable old
baseline in its body or referenced evidence. A correction can reference active
or reopened work and does not require a CHANGELOG counterpart. Its optional
new `Change ID` is needed only if it also has a human-facing change entry.

Finding status is `open`, `dismissed`, or `promoted`. A promoted finding adds
an `Issue` link to its confirmed issue. Issue status is `confirmed`,
`in-progress`, `fixed`, or `accepted-risk`. `Finding` is a link to its source or
`none` for direct confirmation. `Resolution` describes the current outcome;
an open issue can state `pending`. `fixed` requires inspectable correction and
verification evidence; a filled field alone cannot establish either.

For a closure, `Work` links to the roadmap item recorded as completed at that
event. Its author must verify completion before writing the entry. The stored
outcome is historical: reopening current work does not invalidate, rewrite or
redate the original closure. A structural check cannot prove the past state.
For a correction, `Work` links to the relevant work item, which may be active.
A CHANGELOG entry inherits its linked HISTORY entry's target rule, including
an explicit correction. This exception does not create routine per-task entries.
`History` links to the corresponding HISTORY entry. HISTORY preserves the original intent and
acceptance criteria in the entry body or an immutable referenced baseline,
and records each criterion's outcome, evidence or explicit disposition.
It can include related TODO/task IDs without producing separate change entries.
A HISTORY closure may exist without a CHANGELOG entry. Whenever a CHANGELOG
entry exists, its history link and change ID must identify the same event.

`Date` is `DD/MM/YYYY HH:mm +/-HH:mm`, with a real UTC offset, for example
`13/11/2026 12:00 -03:00`. Both surfaces preserve that instant to the minute;
the ordering of entries must not substitute for timestamps. The offset makes
the entry unambiguous across agents and machines. Do not infer historical
minutes or offsets from file modification times.

## Preservation and corrections

Adoption leaves existing entries, identifiers, dates, baselines, producer
versions, evidence and paths unchanged. New entries may be appended after the
marker in an existing file, or placed in an explicitly configured new file.
Legacy findings with `confirmed` are interpreted under their original contract;
they are not silently promoted to ISSUES. Legacy version-based changelogs
remain historical entries, not fabricated minute-dated changes.

Append corrections to HISTORY with references to the superseded claim and the
new evidence. Findings and issue status may evolve, but preserve their source,
confirmation and resolution evidence. A migration never marks work complete,
confirms an issue, changes an old record's profile revision, or rewrites an
old timestamp to make new validation pass. Retain the trusted original schemas
and readers for old operational JSON records.

## Verification boundary

Structural checks can reject missing fields, invalid dates, duplicate IDs,
broken relationships, incompatible entry kinds and inconsistent change pairs.
They cannot prove that a suspicion is a defect, that evidence is sufficient,
that a summary is truthful, or that an undeclared child does not exist.
No second scheduler, database, campaign or runtime workflow is introduced.
