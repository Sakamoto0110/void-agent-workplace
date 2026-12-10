# VAW installation maintenance roadmap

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
**Acceptance:** A1-A6 below.
**Child report:** VAW-OPS-REPORT-R008-1

Give agents unambiguous installation commands, accepted by the owner on 10 December 2026
together with the implementation authorization: `pause`, `pause -All`, `resume`, `check`,
`update -Check`, `update`, `update -Apply`, `rollback` and `uninstall`, built on the lifecycle
work prepared for 0.15. Rationale and decisions: [the plan](../../../docs/installation-commands-plan.md).
The child group is T018-T022.

- A1: Both pause levels refuse every changing operation; read-only operations and `resume` keep working; `pause -All` also hides discovered and native skills that VAW can identify and shows only the resume skill.
- A2: `check` reports the full read-only verification with stable exit codes.
- A3: `update -Check` changes nothing and returns a check code; `update` warns or refuses without a current code and records `-Unchecked`.
- A4: `update -Apply` switches atomically, verifies the bound workplace and native exposure, and restores the previous selection on failure; `rollback` returns to it.
- A5: `uninstall` previews by default and acts only with `-Apply`; `-IncludeGovernance` keeps both typed confirmations.
- A6: Tests on synthetic roots cover every command from source and from an installed package; no real installation changes during qualification.

## VAW-OPS-R009

**Work ID:** VAW-OPS-R009
**Parent:** none
**Status:** active
**Acceptance:** M1-M4 below.
**Child report:** none

Move a registered project or workspace folder while keeping the absolute references
VAW -> installation and installation -> VAW mirrored. The owner accepted this on
10 December 2026 and chose the generic `vaw.ps1 relocate` verb. The first use is moving
the Pixie workspace out of VAW to `C:\Users\Nekovih\dev\PixieEngineWorkspace`.
Plan: [workspace relocation](../../../docs/workspace-relocation-plan.md). The child
group is T023-T024.

- M1: The preview is read-only. It lists every live reference in both directions, the worktree connections and the blockers.
- M2: `-Apply` requires `pause -All`. It moves the folder with a single same-volume rename, rewrites both directions together, repairs worktrees both ways, and verifies the mirror and the binding. It restores everything on failure and refuses a folder in use without changing anything.
- M3: `-Undo` moves back with the same checks once. Evidence outside the folder is never rewritten.
- M4: Pixie runs from the new folder with `installation status` ok and `check` working. The definition no longer assumes a folder inside VAW.
