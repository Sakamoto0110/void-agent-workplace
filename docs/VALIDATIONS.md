# VAW validation evidence

Each attempt identifies the [requirement](VALIDATION_REQUIREMENTS.md), inputs,
environment, replay procedure, observed result and remaining gaps. Preserve
prior attempts when a fix makes the same scenario pass.

<!-- vaw-tracking:1 -->

<!-- vaw:block id="VAW-RUN-001" -->
## Placement and idempotence

**Record ID:** VAW-RUN-001

**Scope:** vaw

**Date:** 28/12/2026 01:00 -03:00

**Requirement:** [VAW-VALREQ-001](VALIDATION_REQUIREMENTS.md#document-placement)

**Environment:** Windows, PowerShell 7.6.9, .NET SDK 11.0.101 and Git 2.56.0.

**Revision:** de239be95cad70b3f1640656d52588a7323644e6 with local Block 10 changes.

**Tree state:** dirty

**Seed:** Temporary roots with legacy and adopted documents.

**Replay:** Run [DocumentationPack.Tests.ps1](../tests/DocumentationPack.Tests.ps1) and compare file snapshots.

**Expected:** Creation is explicit and preserves existing content.

**Actual:** The preview left both roots unchanged. Repeated application preserved bytes and timestamps. Ambiguous, conflicting and linked targets were refused.

**Evidence:** 71 assertions passed. The checker also accepted the non-Git copy after [the tracking fix](ISSUES.md#tracking-outside-git).

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-002" -->
## Investigation lifecycle

**Record ID:** VAW-RUN-002

**Scope:** vaw

**Date:** 28/12/2026 01:00 -03:00

**Requirement:** [VAW-VALREQ-002](VALIDATION_REQUIREMENTS.md#investigation-and-replay)

**Environment:** Windows, PowerShell 7.6.9, .NET SDK 11.0.101 and Git 2.56.0.

**Revision:** de239be95cad70b3f1640656d52588a7323644e6 with local Block 10 changes.

**Tree state:** dirty

**Seed:** Marked and legacy records with cross-scope targets and conflicting retries.

**Replay:** Run [DocumentationRecords.Tests.ps1](../tests/DocumentationRecords.Tests.ps1) and [DocumentationTracking.Tests.ps1](../tests/DocumentationTracking.Tests.ps1).

**Expected:** Each result resolves to one scoped criterion and preserves earlier outcomes.

**Actual:** Reciprocal promotions, dismissals and later retries remained distinct. Malformed records, chronology errors, ambiguous links and false pass claims were rejected.

**Evidence:** 87 foundation assertions and 42 existing tracking assertions passed. The original example also passed with the extension enabled.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-003" -->
## Byte range qualification

**Record ID:** VAW-RUN-003

**Scope:** vaw

**Date:** 28/12/2026 01:00 -03:00

**Requirement:** [VAW-VALREQ-003](VALIDATION_REQUIREMENTS.md#exact-record-retrieval)

**Environment:** Windows, PowerShell 7.6.9, .NET SDK 11.0.101 and Git 2.56.0.

**Revision:** de239be95cad70b3f1640656d52588a7323644e6 with local Block 10 changes.

**Tree state:** dirty

**Seed:** Four UTF-8 layouts, a fenced copy of a real record, two identical member IDs and deliberate changes to sources and coordinates.

**Replay:** Build [DataLab](../tests/DataLab/DataLab.csproj) and run its `blocks`, `test` and `instances` commands.

**Expected:** Only the exact current authorized block is returned.

**Actual:** Exact reads survived Unicode and newline changes after refresh. Bad offsets, invalid records, revoked access and unavailable sources returned no stale text.

**Evidence:** [Record cases](../tests/DataLab/DocumentBlocksCases.cs) passed, including 17 malformed or duplicate cases and a cross-file collision. A full refresh recovered damaged coordinates.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-004" -->
## Initial workspace rehearsal

**Record ID:** VAW-RUN-004

**Scope:** vaw

**Date:** 28/12/2026 00:58 -03:00

**Requirement:** [VAW-VALREQ-004](VALIDATION_REQUIREMENTS.md#workspace-integration)

**Environment:** Windows, PowerShell 7.6.9, .NET SDK 11.0.101 and Git 2.56.0.

**Revision:** de239be95cad70b3f1640656d52588a7323644e6 with local Block 10 changes.

**Tree state:** dirty

**Seed:** Two registered projects and a workspace in one disposable runtime. A fresh Git copy contained the candidate VAW selection.

**Replay:** Prepare [the synthetic set](../tests/DocumentationFoundation.Tests.ps1). To reproduce the original failure, classify changelog-template as doc in a disposable VAW copy and run DataLab search on that committed selection.

**Expected:** The team has one authoritative issue, member identities stay separate and a stale review fails closed.

**Actual:** The workspace test passed after correcting fixture setup and Windows cleanup. The clean VAW snapshot rejected the release template before indexing.

**Evidence:** Path coverage passed but the class check threw before refresh. See [the investigation](ISSUES.md#release-template-classification).

**Result:** failed

**Gaps:** The VAW snapshot was unavailable for the end-to-end workflow.
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-005" -->
## Workspace and VAW replay

**Record ID:** VAW-RUN-005

**Scope:** vaw

**Date:** 28/12/2026 01:00 -03:00

**Requirement:** [VAW-VALREQ-004](VALIDATION_REQUIREMENTS.md#workspace-integration)

**Environment:** Windows, PowerShell 7.6.9, .NET SDK 11.0.101 and Git 2.56.0.

**Revision:** de239be95cad70b3f1640656d52588a7323644e6 with local Block 10 changes.

**Tree state:** dirty

**Seed:** The same project pair, a workspace-owned issue, four selected document types per scope and the corrected VAW selection.

**Replay:** Run [the managed rehearsal](../tests/DocumentationFoundation.Tests.ps1) with the built instance CLI. Prepare a clean copy with DataLab search, then run [the offline workflow](../tests/DocumentWorkflow.Tests.ps1) against it.

**Expected:** The team has one authoritative issue, member identities stay separate and a stale review fails closed.

**Actual:** One local store served three scopes. Two F-1 records remained separate. A single issue resolved in the workspace. A changed member and an incomplete review were rejected. Restoring the approved bytes restored the view.

**Evidence:** The initial, incremental and full refreshes parsed 12, 0 and 12 sources respectively. The VAW snapshot covered 123 texts and three references. All 11 workflow stages passed, including revocation, restoration and removal. [Composition](workspace-composition-plan.md) remains a proposal.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->
