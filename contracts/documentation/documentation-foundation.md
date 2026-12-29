# Documentation foundation

A project can keep an investigation usable on a clean checkout with eight
Markdown files. An optional local index can locate a record without loading
its neighbors into an agent conversation. Read the
[working example](../../docs/FINDINGS.md#workspace-tracking-may-require-git)
or open the [templates](../../templates/documentation/README.md).

## Choose one owner

| Document | What belongs here | Workspace responsibility |
| --- | --- | --- |
| README.md | Entry points and how to use the project | Explain how to work across members |
| ROADMAP.md | Direction and acceptance | Set the shared objectives |
| TODO.md | Accepted work with a parent | Coordinate work that crosses boundaries |
| FINDINGS.md | One observation per investigation | Record suspected integration problems |
| ISSUES.md | Confirmed problems and reports | Own the integrated defect |
| VALIDATION_REQUIREMENTS.md | Criteria agreed before testing | Define the expected interaction |
| VALIDATIONS.md | Actual runs, gaps and replay instructions | Record the integrated result |
| CHANGELOG.md | Dated effects for users | Consolidate member effects for the release |

Keep a local concern with its module or project. If two projects disagree
on an interface, record the investigation once in the workspace. Link
member tasks for the separate fixes. A member's independent observations
stay readable in the workspace view. That view cannot close or edit them.
A workspace changelog groups effects for the reader. It does not duplicate
a member's private evidence. Follow the [release contract](../changelog/changelog-contract.md)
when preparing public copy.

## Adopt without rewriting

Run the [preview](../../README.md#start-or-adopt-the-eight-documents) from the
VAW checkout. The target must exist. The pack reuses an existing file in the
root or in `docs/`, prefers the root for a missing README and places other new
files under `docs/`. Inspect the returned path, action and tracking selection.
Use `-Paths @{findings='review/Notes.md'}` to select a different location.
Supported keys are `readme`, `roadmap`, `todo`, `findings`, `issues`,
`requirements`, `validations` and `changelog`. Use `-IncludeHistory` to add
`history` when recording internal change events. Keep any existing tasklists.

Paths and the pack's optional `-ConfigPath` are relative to the target.
Pass the resulting file's full path to the separate checker. If a config
already exists with other content, choose a new destination and review the
tracking selection alongside the original settings. Do not replace an
existing checker profile. To adopt a legacy document, preserve the old text,
append a single standalone `<!-- vaw-tracking:1 -->` and select the path in
the configuration. Files without that marker stay outside tracking. README
is a guide. Fenced examples cannot create entries.

Repeat the reviewed options with `-Apply` to create missing files. The
operation refuses ambiguous choices, conflicting destinations, links and
nested repositories. Creation is exclusive per file. After interruption,
inspect any partial file and rerun the preview. To undo adoption, remove
only unchanged files you created and revert your own selection edits.
An explicit `-TrackingOnly` check needs no Git repository at the workspace
root. Automatic file discovery and the managed review have their own Git
requirements. Creating guides never grants access or enrolls documents.

For a versioned workspace root, check the
[portable file list](../binding/workspace-composition.md#shared-documentation)
before applying the pack. Keep a single owner for shared decisions. Link
member records from the workspace and retain the member's own scope ID.
Review [local indexing](../../tools/databases/README.md) separately.

## From a suspicion to a report

Use [tracking version 1](tracking-records.md) with the Boolean
`tracking.foundation` set to true. It keeps unmarked earlier entries under
their existing rules. After the tracking marker, wrap a new entry as follows.

```markdown
<!-- vaw:block id="VIEW-F-001" -->
## Label appears twice

**Record ID:** VIEW-F-001
**Scope:** viewer
**Date:** 01/05/2026 12:00 +00:00
**Status:** open
**Observation:** A single selection displayed the label twice.
**Evidence:** Both labels appeared after opening the detail pane.
**Investigation:** Compare the selection IDs in the list and detail pane.
**Outcome:** pending
**Disposition:** Review the reproduction before scheduling work.
<!-- vaw:end -->
```

Preserve the observation, distinguish hypotheses from observations and add
the evidence from each investigation. Never promote a suspicion on severity
alone. Set these fields together.

| Outcome | Status | Next record |
| --- | --- | --- |
| pending or inconclusive | open | Keep the question and next check here |
| dismissed, confirmed-behavior or documented-limitation | dismissed | Retain the reason and evidence here |
| confirmed-defect | promoted | Link one marked issue and link back to this finding |

On a confirmed defect, give the report its own ID, scope and date. Explain
the problem, trigger, investigation and evidence, severity, status and
resolution. Use `Finding: none` only for direct confirmation. See the
[issue example](../../templates/documentation/ISSUES.md). A confirmed issue
can await scheduling. Accepted work follows the
[planning contract](planning-and-closure.md).

## Define acceptance before the run

Select `requirements` and `validations` in the checker. Both kinds require
marked blocks. Use a stable ID per requirement. Record the target, scenario,
expected result, expected failures and acceptance criteria before starting.
A material change to those terms needs a new ID. Keep previous attempts.

Give each attempt a new ID and a dated link to its requirement in the same
scope. Record environment, revision, clean or dirty tree, seed, replay steps,
the exact expected result, actual result, evidence, result and gaps. Use
`none` for an inapplicable seed. Use `passed` with no gaps, or `partial`
or `failed` with explicit gaps. Use the templates for exact field spelling.

The checker reports unattempted criteria and summarizes the latest dated
attempt per criterion. Dates use `dd/MM/yyyy HH:mm zzz`. Comparison uses UTC.
If timestamps tie, failed takes precedence over partial and partial over
passed. Review ordering within a minute and the substance of the evidence
manually. A structural pass proves neither product acceptance nor execution.
Store private reports and instance details only at their authorized owner.
Use technical history for corrections and pair a dated internal change with
its closure using distinct record IDs and the same change ID.

## Exact reads

Place each delimiter alone at column zero. The next line after an opening
marker is a level-two heading. Include exactly one matching `Record ID`
or `Work ID` for planning. IDs are case sensitive and match
`[A-Za-z0-9][A-Za-z0-9._-]*`. Never reuse an ID in its scope. Keep examples
inside a code fence. The closing delimiter ends the byte range before the
next newline. Existing unmarked content remains available to normal readers.

[Reviewed queries](../../tools/databases/README.md#reviewed-documentation)
use a local index. Ranked search discovers sources. A known record needs
only its authorized scope and ID. The listing gives the source identity,
repository, path, heading, revision, tree state, zero-based offset, byte
length and SHA-256 of each returned UTF-8 block. The range includes both
delimiters. A BOM and mixed newlines count as stored. Historical sources,
references, templates and handoff payloads cannot supply current blocks.

A managed request checks the complete private review, Git state and source
digests. A missing member invalidates that review. The library can also
report omitted scopes when given an authorized subset. The reader verifies
the original file and the range before returning text. A small response
can still require hashing full files. Never use an old offset or a cached
copy as permission. Reapprove changed inputs before refreshing the index.
A full refresh reconstructs the derived projection after damaged coordinates.
Keep the original Markdown. This operation neither persists an agent transcript
nor injects a result into another session.
