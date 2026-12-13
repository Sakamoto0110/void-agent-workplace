# VAW installation maintenance roadmap

Each phase delivers a capability an operator can use or an outcome they can verify.

## Dependencies

```mermaid
graph LR
    R008["R008<br/>Installation commands"] -->|Apply and verify| R009["R009<br/>Workspace relocation"]
```

Applying a relocation requires `pause -All`. The operator then uses `check` to
verify the installation at its new path. The preview can run before the pause.

## Delivery overview

| Phase | Version | Status | Current outcome |
| --- | --- | --- | --- |
| [R008 — Manage an installation](#vaw-ops-r008) | 0.15.0.0 | Completed | Pixie adopted the installation commands. |
| [R009 — Move a workspace and keep it working](#vaw-ops-r009) | 0.15.0.0 (command) | Active | Pixie moved and `check` worked at the new path. Member documentation and governance commits are pending. |

The [earlier maintenance phases](#vaw-ops-r001) are recorded below.

<!-- vaw-tracking:1 -->

## VAW-OPS-R001

**Work ID:** VAW-OPS-R001
**Parent:** none
**Status:** completed
**Evidence:** [Executed preparation and selection](EVIDENCE.md#validation).
**Acceptance:** C1-C3 in the [accepted baseline](BASELINE.md).
**Child report:** VAW-OPS-REPORT-R001-1

Prepare production tracking while correcting the six selected documentation skills.
The only child group is [VAW-OPS-T001 and VAW-OPS-T002](TODO.md).

## VAW-OPS-R002

**Work ID:** VAW-OPS-R002
**Parent:** none
**Status:** completed
**Evidence:** [Native qualification and resumed sweep](EVIDENCE.md#native-validation).
**Acceptance:** Native discovery reaches this scope through its own profile and private binding for both agents; the adoption guide describes production accurately; qualification and resumed sweep preserve old records, Pixie state and recovery.
**Child report:** VAW-OPS-REPORT-R002-1

Owner-authorized correction after the discovery sweep. The child group is
VAW-OPS-T003, VAW-OPS-T004 and VAW-OPS-T005. This is new bounded correction work;
it does not rewrite VAW-OPS-R001 or imply product adoption.

## VAW-OPS-R003

**Work ID:** VAW-OPS-R003
**Parent:** none
**Status:** completed
**Evidence:** [Accepted criteria](EVIDENCE.md#canonical-root-acceptance).
**Acceptance:** C1-C5 in the [canonical-root baseline](BASELINE.md#canonical-root-transition).
**Child report:** VAW-OPS-REPORT-R003-1

Commit and adopt VAW 0.8 at the original root with understandable discovery,
bounded Events adoption and preserved recovery. The child group is T006/T007.

## VAW-OPS-R004

**Work ID:** VAW-OPS-R004
**Parent:** none
**Status:** completed
**Acceptance:** D1-D3 in the [hardening baseline](BASELINE.md#post-transfer-activation-hardening).
**Child report:** VAW-OPS-REPORT-R004-1
**Evidence:** [Qualified hardening](EVIDENCE.md#post-transfer-activation-hardening).

Prevent legacy activation from discarding qualified metadata and reconcile current
discovery guidance. The complete child group is T008.

## VAW-OPS-R005

**Work ID:** VAW-OPS-R005
**Parent:** none
**Status:** completed
**Acceptance:** S1-S3 in the [reconciliation baseline](BASELINE.md#scoped-documentation-reconciliation).
**Child report:** VAW-OPS-REPORT-R005-1
**Evidence:** [Reconciliation evidence](EVIDENCE.md#scoped-documentation-reconciliation).

Reconcile the scoped documentation commits with the installed 0.8 line. The
complete child group is T009, T010 and T011.

## VAW-OPS-R006

**Work ID:** VAW-OPS-R006
**Parent:** none
**Status:** completed
**Acceptance:** B1-B4 in the [baseline management criteria](BASELINE.md#baseline-management-and-workspace-admission).
**Child report:** VAW-OPS-REPORT-R006-1

Owner-authorized implementation and workspace deployment on 15 November 2026.
The child group is T012, T013 and T014. The capability must stay independent of
Pixie; project-specific SDK interpretation remains in consumer governance.
Existing product work, comparison SDKs, old packages and historical records
remain preserved. Direct unintegrated tool paths are not claimed contained.
**Evidence:** [Baseline deployment acceptance](EVIDENCE.md#baseline-deployment-acceptance).

## VAW-OPS-R007

**Work ID:** VAW-OPS-R007
**Parent:** none
**Status:** completed
**Acceptance:** P1-P4 in the [manual propagation criteria](BASELINE.md#manual-baseline-propagation).
**Child report:** VAW-OPS-REPORT-R007-1

Complete the operational propagation missing from the initial baseline authority:
one explicit owner notice must coordinate eligible workspaces, prepare and verify
their inputs, and report partial completion honestly. T015-T017 form the group.
The owner authorized implementation on 15 November 2026. A future watcher can
invoke this same command; no background watcher or heartbeat is introduced here.
**Evidence:** [Manual propagation acceptance](EVIDENCE.md#manual-propagation-acceptance).

## VAW-OPS-R008

**Work ID:** VAW-OPS-R008
**Parent:** none
**Status:** completed
**Evidence:** [Installation commands acceptance](EVIDENCE.md#installation-commands-acceptance).
**Acceptance:** A1-A6 below.
**Child report:** VAW-OPS-REPORT-R008-1

### Manage a VAW installation

An operator can inspect an installation, pause changes, apply a verified update,
roll back to the previous selection, and preview an uninstall.

The owner accepted the command set and authorized implementation on 10 December
2026. The [installation commands plan](../../../docs/installation-commands-plan.md)
records the decisions and how they build on the 0.15 lifecycle work. The child
group is T018-T022.

#### Done when

- A1: Both pause levels refuse every changing operation; read-only operations and `resume` keep working; `pause -All` also hides discovered and native skills that VAW can identify and shows only the resume skill.
- A2: `check` reports the full read-only verification with stable exit codes.
- A3: `update -Check` changes nothing and returns a check code; `update` warns or refuses without a current code and records `-Unchecked`.
- A4: `update -Apply` switches atomically, verifies the bound workplace and native exposure, and restores the previous selection on failure; `rollback` returns to it.
- A5: `uninstall` previews by default and acts only with `-Apply`; `-IncludeGovernance` keeps both typed confirmations.
- A6: Tests on synthetic roots cover every command from source and from an installed package; no real installation changes during qualification.

#### What was verified

The acceptance record covers A1-A6 and the 10 December 2026 Pixie update to
0.15.0.0. After the update, installation status was `ok`, `check` worked for
each component, and the installed catalog listed 12 skills. Pixie's root
`.agents/skills` was a plain directory outside the link swap. The qualification
also records four pre-existing suite failures. See the [closure](HISTORY.md#vaw-ops-h009).

## VAW-OPS-R009

**Work ID:** VAW-OPS-R009
**Parent:** none
**Status:** active
**Acceptance:** M1-M4 below.
**Child report:** none

### Move a workspace and keep it working

An operator can move a registered project or workspace to a new folder while
keeping the absolute references between VAW and the installation correct in
both directions.

The owner accepted this on 10 December 2026 and chose the generic `vaw.ps1 relocate`
verb. The [workspace relocation plan](../../../docs/workspace-relocation-plan.md)
describes the first use, moving Pixie out of VAW to
`C:\Users\Nekovih\dev\PixieEngineWorkspace`. The child group is T023-T024.

#### Done when

- M1: The preview is read-only. It lists every live reference in both directions, the worktree connections and the blockers.
- M2: `-Apply` requires `pause -All`. It moves the folder with a single same-volume rename, rewrites both directions together, repairs worktrees both ways, and verifies the mirror and the binding. It restores everything on failure and refuses a folder in use without changing anything.
- M3: `-Undo` moves back with the same checks once. Evidence outside the folder is never rewritten.
- M4: Pixie runs from the new folder with `installation status` ok and `check` working. The definition no longer assumes a folder inside VAW.

#### What was verified

| Criteria | Scenario | Result | Evidence |
| --- | --- | --- | --- |
| M1-M3 | Synthetic workspace with a nested project and worktrees linked in both directions | Passed on 13 December 2026. Covered read-only preview, safe refusal, recovery after failed verification, and one-time undo. | [Test run](EVIDENCE.md#synthetic-relocation-verification) |
| M4 | Live Pixie relocation on 10 December 2026 | The relocation and a working `check` at the new path were recorded. The definition and baseline were updated. | [T024](TODO.md#vaw-ops-t024) |

#### What remains

Commit the member documentation and the workplace definition revision in the
governance repository. [T024](TODO.md#vaw-ops-t024) tracks both follow-ups.
