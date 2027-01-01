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

<!-- vaw:block id="VAW-RUN-012" -->
## Root history and routing

**Record ID:** VAW-RUN-012

**Scope:** vaw

**Date:** 29/12/2026 00:49 -03:00

**Requirement:** [VAW-VALREQ-009](VALIDATION_REQUIREMENTS.md#independent-workspace-root-history)

**Environment:** Windows, PowerShell 7.6.9 and Git.

**Revision:** 8b9a9b6 with local changes for shared workspace documents.

**Tree state:** dirty

**Seed:** The transfer rehearsal, an independent clone, and both allowed spellings of the optional documentation directory. Keep a private file outside the tracked set.

**Replay:** Run [root checks](../tests/CompositionRoot.Tests.ps1) with WithTools, [discovery](../tests/WorkspaceRootDiscovery.Tests.ps1) and [transfer](../tests/RootMigration.Tests.ps1). For an authorized transition, compare all prior refs, registry entries, worktrees and adapters before and after transfer. Verify the recovery bundle, root audit, qualified solution and Setup probe.

**Expected:** Preserve the original commits, private data and member identities across transfer, repeat verification and recovery.

**Actual:** The installed transitions retained the original histories and independent project checkouts. The installation probes resolved the declared members. The extended reader accepted both layouts and refused extra paths, a different scope and incomplete tracking.

**Evidence:** The original transfer retained its private recovery records. The repeated transfer suite covered interrupted operations and reverse recovery. Standalone and root checks passed 55 assertions and discovery passed 23. Installed routing was checked separately on the original layout. The optional layout was exercised with disposable repositories.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-011" -->
## Root transition rehearsal

**Record ID:** VAW-RUN-011

**Scope:** vaw

**Date:** 28/12/2026 22:15 -03:00

**Requirement:** [VAW-VALREQ-009](VALIDATION_REQUIREMENTS.md#independent-workspace-root-history)

**Environment:** Windows, PowerShell 7.6.9 and Git 2.56.0.

**Revision:** ecf33f56e8ad8f6c4e1a8169a123fa005505d242 with local workspace root changes.

**Tree state:** dirty

**Seed:** Disposable Git repositories, a two-commit definition with an extra branch and tag, a private marker, an occupied target and a later withdrawn private path.

**Replay:** Run [transfer](../tests/RootMigration.Tests.ps1), [discovery](../tests/WorkspaceRootDiscovery.Tests.ps1) and [standalone preparation](../tests/CompositionRoot.Tests.ps1) with the last suite's WithTools switch.

**Expected:** Preserve the original commits, private data and member identities across transfer, repeat verification and recovery.

**Actual:** The root retained both commits and refused forced staging. Fresh preparation repeated without changes. Recovery restored the original layout after process termination during transfer and reverse recovery.

**Evidence:** Eight move boundaries tested in each direction. Two child processes exited at controlled checkpoints. Standalone preparation passed 28 checks including a failed acquisition and retry through local Git transport. The scope excludes hosted publication, external Git services, physical disk failure and product compilation.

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

<!-- vaw:block id="VAW-RUN-006" -->
## Authority checks

**Record ID:** VAW-RUN-006

**Scope:** vaw

**Date:** 28/12/2026 01:44 -03:00

**Requirement:** [VAW-VALREQ-005](VALIDATION_REQUIREMENTS.md#authority-and-local-projections)

**Environment:** Windows, PowerShell 7.6.9, Git 2.56.0 and Visual Studio 2026.

**Revision:** 7357cc7125cccebdf4fab1b6a375ce98355f202b with local Block 11 changes.

**Tree state:** dirty

**Seed:** Installed members, existing private history and a selected workplace with multiple clients.

**Replay:** Run [authority checks](../tests/CompositionAuthority.Tests.ps1) with the approved roots and full inventory, then compare installation, document and deployment routes.

**Expected:** Each profile resolves to one independent checkout. Consumption grants no privileges.

**Actual:** The independent reader and the registered member set agreed. Comparing active bytes exposed older historical records without selecting them.

**Evidence:** The full inventory suite passed 45 checks. Bridge scope guard and deployment preview resolved membership without connecting or publishing. No installation was migrated.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-007" -->
## Portable input checks

**Record ID:** VAW-RUN-007

**Scope:** vaw

**Date:** 28/12/2026 01:44 -03:00

**Requirement:** [VAW-VALREQ-006](VALIDATION_REQUIREMENTS.md#reviewed-composition-inputs)

**Environment:** Windows, PowerShell 7.6.9, Git 2.56.0 and Visual Studio 2026.

**Revision:** 7357cc7125cccebdf4fab1b6a375ce98355f202b with local Block 11 changes.

**Tree state:** dirty

**Seed:** A reviewed Git tree with a separate workplace, solution recipe, member locators and package claims.

**Replay:** Run [definition checks](../tests/CompositionDefinition.Tests.ps1) on each reviewed pair. Compare file bytes to the committed blobs and ZIP.

**Expected:** Membership has one source and every locator is accounted for.

**Actual:** Extra fields, ambiguous paths, wrong origins, private values, changed commits, conflicting packages and build cycles were refused. Documentation cycles remained usable.

**Evidence:** The checks cover two independent five-file Git trees and their archives. Each selection passed 20 assertions. Review the contents and history of a definition manually before publication.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-008" -->
## Initial integration checks

**Record ID:** VAW-RUN-008

**Scope:** vaw

**Date:** 28/12/2026 01:38 -03:00

**Requirement:** [VAW-VALREQ-007](VALIDATION_REQUIREMENTS.md#repeatable-workspace-preparation)

**Environment:** Windows, PowerShell 7.6.9, Git 2.56.0 and Visual Studio 2026.

**Revision:** 7357cc7125cccebdf4fab1b6a375ce98355f202b with local Block 11 changes.

**Tree state:** dirty

**Seed:** Read native command metadata without an output root and resolve a catalog with authored inputs.

**Replay:** Inspect the generated MSBuild properties. Verify a catalog that lists both source and distribution digests without a consumer mapping.

**Expected:** Only approved source revisions qualify. A repeat preserves existing work and dependencies.

**Actual:** A native command expanded an empty root into a path at the root of the current drive. Another preview treated authored catalog sources as missing payloads.

**Evidence:** The first projection was withdrawn with its exact operation ID. Eight boundary digests matched. The failed catalog preview made no output changes.

**Result:** failed

**Gaps:** Require an existing absolute build destination and resolve authored inputs through a reviewed mapping.
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-009" -->
## Direct integration replay

**Record ID:** VAW-RUN-009

**Scope:** vaw

**Date:** 28/12/2026 01:44 -03:00

**Requirement:** [VAW-VALREQ-007](VALIDATION_REQUIREMENTS.md#repeatable-workspace-preparation)

**Environment:** Windows, PowerShell 7.6.9, Git 2.56.0 and Visual Studio 2026.

**Revision:** 7357cc7125cccebdf4fab1b6a375ce98355f202b with local Block 11 changes.

**Tree state:** dirty

**Seed:** Independent checkouts, two versions of the same SDK payload at one product version, a source-backed catalog and native and managed solution recipes.

**Replay:** Run [source and solution checks](../tests/CompositionSolution.Tests.ps1). Use the [command sequence](../contracts/binding/workspace-composition.md#use-the-existing-checkouts-or-provision-a-new-machine) twice and inspect project lists and native properties.

**Expected:** Only approved source revisions qualify. A repeat preserves existing work and dependencies.

**Actual:** The qualified selection and development selection both regenerated and verified. Untracked private files prevented strict qualification on the latter. All selected member commits, tracked integration inputs, package digests and solution references matched.

**Evidence:** The independent planner checked regular Git trees without registration. The live replay preserved existing files. Both second preparations returned unchanged. The .NET CLI listed every project and MSBuild showed a refusal command without a build root. This exercised direct reuse of existing checkouts. A new machine needs access to every pinned commit and SDK. No network acquisition, IDE session, compilation or product qualification was run.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-010" -->
## Composition recovery

**Record ID:** VAW-RUN-010

**Scope:** vaw

**Date:** 28/12/2026 01:44 -03:00

**Requirement:** [VAW-VALREQ-008](VALIDATION_REQUIREMENTS.md#interrupted-workspace-preparation)

**Environment:** Windows, PowerShell 7.6.9, Git 2.56.0 and Visual Studio 2026.

**Revision:** 7357cc7125cccebdf4fab1b6a375ce98355f202b with local Block 11 changes.

**Tree state:** dirty

**Seed:** A bounded live probe with existing and new outputs, interrupted writers, active readers and two references to one shared package.

**Replay:** Run [recovery checks](../tests/CompositionRecovery.Tests.ps1) on a permitted workspace with its reviewed definition. Compare source, package and unrelated output identities afterwards.

**Expected:** Recovery preserves other consumers and reports any conflict.

**Actual:** Recovery refused changed identities, links, competing writers and budget exhaustion. Reverting one consumer reference preserved the other reader and the original package.

**Evidence:** The final run passed 133 assertions with 13 process interruptions across staging, application, commit and undo. The probe removed only its own temporary records. A prepublication exit can leave an inert private stage. Physical power loss and disk exhaustion were not induced. The exercise removed composition references only.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-013" -->
## RC2 installation and recovery

**Record ID:** VAW-RUN-013

**Scope:** vaw

**Date:** 01/01/2027 02:36 -03:00

**Requirement:** [VAW-VALREQ-010](VALIDATION_REQUIREMENTS.md#private-release-candidate)

**Environment:** Windows x64, PowerShell 7.6.9, Git 2.56.0 and .NET SDK 10.0.402 for the desktop build. The instance CLI used the system SDK.

**Revision:** 6068f11465a078ef516e718e09dea7d862888db2

**Tree state:** clean

**Seed:** An isolated local clone, verified portable PowerShell, an initial desktop build at 3abd8b7, two synthetic workspace members, both previous-generation reader pairs and disposable standalone and workspace stores.

**Replay:** Follow the [RC2 checks](release-candidate-2.md#reproduce-the-checks). Build the initial revision before updating the same clone to this one. Match all three executable revisions to Git, compare the runtime file set to the committed export plus the two generic freezes, and rehash each desktop inventory entry.

**Expected:** Setup, Bridge and the deployment host identify the source revision. Setup and the CLI can inspect the previous selection without executing its adapters. Returning to the original reader preserves every pin.

**Actual:** The clean build and subsequent update passed. All three executables reported the expected version and revision. The runtime contained 302 committed inputs and two fresh protection markers. All 312 desktop file hashes matched. The synthetic workspace returned to its original reader with unchanged selectors, registrations, bindings and packages.

**Evidence:** The Setup rehearsal passed 32 checks. The generation tests rejected altered inventories, ambiguous versions and unsupported pairs. The same runtime code passed both native maintenance cases, six Bridge migration tests, three storage transition tests and four return tests. The isolated instance tests covered cold backup, restore, online and offline write refusal, enrollment of a standalone project and a five-scope workspace, and rejection of stale reviews. Versioning passed 15 assertions. Both release note and Git history suites passed.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-014" -->
## Initial stable transition checks

**Record ID:** VAW-RUN-014

**Scope:** vaw

**Date:** 01/01/2027 02:59 -03:00

**Requirement:** [VAW-VALREQ-011](VALIDATION_REQUIREMENTS.md#stable-package-transition)

**Environment:** Windows x64, PowerShell 7.6.9, .NET SDK 10.0.402 and Python 3.15.

**Revision:** de6e25da648ef054cb1b16951d863fe27e5f74b2 with the new regression and transition tests under development.

**Tree state:** dirty

**Seed:** Separate RC2 and 1.0 builds with disposable project, two-member workspace, temporary native client profiles and synthetic data.

**Replay:** Run the [standalone update regression](../apps/Vaw.Setup.Tests/update-smoke.py) against the first 1.0 build. Change only the installed command bytes after reviewing the two-adapter selection.

**Expected:** A clean 1.0 install identifies its source and exposes both agent catalogs. An older selection allows inspection only. A matching 1.0 selection accepts writes. The offline return preserves newer user work, policy and committed data, original packages and protection markers.

**Actual:** The command changed but the review token stayed the same. The reader and offline transition checks passed after correcting two test inputs.

**Evidence:** [Review drift](ISSUES.md#standalone-review-missed-changed-command-bytes) blocked acceptance. The first test also expected a remote binding file for a local project. Local binding uses the activation record. The scoped storage test needs the fixture executable instead of a direct DLL launch. Both corrected invocations passed.

**Result:** failed

**Gaps:** Repeat with content-bound reviews and a complete two-reader rehearsal.
<!-- vaw:end -->

<!-- vaw:block id="VAW-RUN-015" -->
## Stable transition replay

**Record ID:** VAW-RUN-015

**Scope:** vaw

**Date:** 01/01/2027 03:08 -03:00

**Requirement:** [VAW-VALREQ-011](VALIDATION_REQUIREMENTS.md#stable-package-transition)

**Environment:** Windows x64, PowerShell 7.6.9, .NET SDK 10.0.402 for desktop builds, Git 2.56.0 and Python 3.15.

**Revision:** dc83bcacc23a368fcb357d573bf719e33a4f5359. The preceding 1.0 build at de6e25d supplied the unchanged native application sources for the WPF and native discovery tests. The previous distribution used bdf5112.

**Tree state:** clean

**Seed:** Independent build clone, two unpacked readers, disposable local project and two-repository workspace, both adapter types, temporary client homes and generated stores.

**Replay:** Run the [stable procedure](release-1.0.md#repeat-the-private-qualification) and the [WPF and transport tests](../apps/Vaw.Setup.Tests/README.md). Compare the desktop file inventory, inspect the exported runtime, then rehash the portable files after a ZIP round trip. Repeat the [ranking cases](ISSUES.md#four-paraphrases-miss-their-expected-section) independently.

**Expected:** A clean 1.0 install identifies its source and exposes both agent catalogs. An older selection allows inspection only. A matching 1.0 selection accepts writes. The offline return preserves newer user work, policy and committed data, original packages and protection markers.

**Actual:** Both installed readers passed the cold rehearsal. Setup kept exclusions and the previous receipt. Changing either an installed command or a source module invalidated the review. A workspace mismatch refused writes. The matching candidate ran all four catalogs and changed a member rule. The previous reader retained the new rule, project edits and committed rows after return.

**Evidence:** The test interrupted both directions for each installation type. The build verified 313 desktop entries and 305 runtime files. All 972 entries in the portable preflight archive matched. The Codex app server listed five tools and Claude Code connected in a disposable home. Native peers exchanged messages in both directions. Independent tests covered swapped and missing stores, interrupted recovery, backup, access loss and post-write rollback refusal. WPF checks covered two widths per installation view.

**Result:** passed

**Gaps:** none

This result covers the defined offline Windows scope. The exact integrated
archive has its own build identity, asset digest and publication record.
The rehearsal does not establish live adoption, hardware failure tolerance,
or general workspace switching. See the [open search issue](ISSUES.md#four-paraphrases-miss-their-expected-section)
for the separate ranking limitation.
<!-- vaw:end -->
