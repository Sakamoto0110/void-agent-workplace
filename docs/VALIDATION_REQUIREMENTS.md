# VAW validation requirements

Each entry defines acceptance before execution. Compare the dated
[attempts](VALIDATIONS.md) with the criterion in force at the time.
A change in acceptance gets a new ID. Earlier results retain their meaning.

<!-- vaw-tracking:1 -->

<!-- vaw:block id="VAW-VALREQ-001" -->
## Document placement

**Record ID:** VAW-VALREQ-001

**Scope:** vaw

**Date:** 28/12/2026 00:46 -03:00

**Target:** PowerShell documentation pack

**Scenario:** Preview, apply twice and review existing layouts on standalone and non-Git workspace roots.

**Expected:** Creation is explicit and preserves existing content.

**Expected failures:** An ambiguous mapping, an unsafe link or a conflicting file must stop the operation.

**Acceptance:** Both runs preserve existing bytes. The second creates no duplicates. Explicit tracking works on a non-Git workspace.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-002" -->
## Investigation and replay

**Record ID:** VAW-VALREQ-002

**Scope:** vaw

**Date:** 28/12/2026 00:46 -03:00

**Target:** Tracking and historical compatibility

**Scenario:** Trace an observation through investigation, defect classification, requirements and distinct execution attempts.

**Expected:** Each result resolves to one scoped criterion and preserves earlier outcomes.

**Expected failures:** Reject mismatched links, duplicate IDs, invalid dates and unsupported claims of complete coverage.

**Acceptance:** Legacy tracking remains valid. A dismissed suspicion can stay closed without an issue, and a confirmed defect has an individual report.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-003" -->
## Exact record retrieval

**Record ID:** VAW-VALREQ-003

**Scope:** vaw

**Date:** 28/12/2026 00:46 -03:00

**Target:** Scoped SQLite documentation projection

**Scenario:** Index marked UTF-8 records and retrieve one by scope and ID after layout and authorization changes.

**Expected:** Only the exact current authorized block is returned.

**Expected failures:** Refuse malformed delimiters, duplicate IDs in scope, shifted offsets, missing sources and revoked access.

**Acceptance:** Cover mixed newlines, byte order mark, Unicode and fences. Records with equal IDs under different scopes stay distinct.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-004" -->
## Workspace integration

**Record ID:** VAW-VALREQ-004

**Scope:** vaw

**Date:** 28/12/2026 00:46 -03:00

**Target:** Documentation command line and local data owner

**Scenario:** Prepare a synthetic team and two members. Open a single integration issue, list scoped records and exercise search and exact reads before changing one input.

**Expected:** The team has one authoritative issue, member identities stay separate and a stale review fails closed.

**Expected failures:** Reject an unavailable member or changed review, invalid selectors and a request with no local authority.

**Acceptance:** Verify the public command path, scope boundaries, no additional member stores, the VAW document set, and review the separate composition plan.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-005" -->
## Authority and local projections

**Record ID:** VAW-VALREQ-005

**Scope:** vaw

**Date:** 28/12/2026 01:22 -03:00

**Target:** Workplace ownership

**Scenario:** Resolve active member identities and compare routes before and after preparation.

**Expected:** Each profile resolves to one independent checkout. Consumption grants no privileges.

**Expected failures:** Reject conflicting owners, unsupported revisions and stale projections.

**Acceptance:** Review effective documentation, packages, Bridge, baseline and deployment scope without changing them.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-006" -->
## Reviewed composition inputs

**Record ID:** VAW-VALREQ-006

**Scope:** vaw

**Date:** 28/12/2026 01:22 -03:00

**Target:** Portable definition

**Scenario:** Compare the declared inputs with the committed tree and distribution archive.

**Expected:** Membership has one source and every locator is accounted for.

**Expected failures:** Reject local state, extra inputs, aliases, drift and duplicate keys.

**Acceptance:** Read a reviewed definition offline and verify byte identity and origin before reuse.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-007" -->
## Repeatable workspace preparation

**Record ID:** VAW-VALREQ-007

**Scope:** vaw

**Date:** 28/12/2026 01:22 -03:00

**Target:** Development and qualified reconstruction

**Scenario:** Prepare independent member checkouts with shared packages. Generate and inspect the integration twice.

**Expected:** Only approved source revisions qualify. A repeat preserves existing work and dependencies.

**Expected failures:** Reject missing tools, incompatible pins, wrong sources, unresolved references and insufficient budget.

**Acceptance:** Resolve exact source identities, verify project and filter references, and observe an unchanged second preparation.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-008" -->
## Interrupted workspace preparation

**Record ID:** VAW-VALREQ-008

**Scope:** vaw

**Date:** 28/12/2026 01:22 -03:00

**Target:** Composition journal

**Scenario:** Stop between writes, resume recovery and introduce an unexpected edit. Remove one consumer projection.

**Expected:** Recovery preserves other consumers and reports any conflict.

**Expected failures:** Reject competing operations, invalid links and stale plans. Never overwrite a concurrent change.

**Acceptance:** Verify prior identities and shared inputs after recovery and retain a precise record of incomplete work.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-009" -->
## Independent workspace root history

**Record ID:** VAW-VALREQ-009

**Scope:** vaw

**Date:** 28/12/2026 22:15 -03:00

**Target:** Workspace root migration

**Scenario:** Reconstruct an isolated workspace from independent sources and move reviewed integration history into the existing root. Interrupt transfer and recovery.

**Expected:** Preserve the original commits, private data and member identities across transfer, repeat verification and recovery.

**Expected failures:** Refuse extra index entries, private historical paths, occupied destinations, changed origins and concurrent operations.

**Acceptance:** Verify the root and its source independently, check a clean bootstrap and prove recovery after a terminated process.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-010" -->
## Private release candidate

**Record ID:** VAW-VALREQ-010

**Scope:** vaw

**Date:** 01/01/2027 02:30 -03:00

**Target:** VAW 1.0 RC2 on Windows x64

**Scenario:** Build the tools from a clean checkout. Generate a workspace with two members, inspect its pinned adapters with the next reader and return to the original host. Rehearse isolated Bridge maintenance, instance recovery and document enrollment.

**Expected:** Setup, Bridge and the deployment host identify the source revision. Setup and the CLI can inspect the previous selection without executing its adapters. Returning to the original reader preserves every pin.

**Expected failures:** Reject ambiguous versions, unsupported pairs, altered inventories, writes across generations and private state submitted as a runtime input.

**Acceptance:** Check the package inventory, both exact reader pairs, a complete offline backup and restore, an interrupted migration, and the original selection after the rehearsal. No live activation, repository visibility, product version or owner decision changes.
<!-- vaw:end -->

<!-- vaw:block id="VAW-VALREQ-011" -->
## Stable package transition

**Record ID:** VAW-VALREQ-011

**Scope:** vaw

**Date:** 01/01/2027 02:58 -03:00

**Target:** Private VAW 1.0.0 for Windows x64, including a cold rehearsal from the exact RC2 package.

**Scenario:** Build and verify the committed candidate. Provision new local and workspace registrations with the previous distribution. Review a standalone update, install the candidate adapters and return to the prior receipt. Exercise both readers on the same workspace, qualify its new edition offline and switch back after new writes. Interrupt both directions in separate processes.

**Expected:** A clean 1.0 install identifies its source and exposes both agent catalogs. An older selection allows inspection only. A matching 1.0 selection accepts writes. The offline return preserves newer user work, policy and committed data, original packages and protection markers.

**Expected failures:** Reject stale reviews, drift in the reviewed inputs, unsupported readers, an incomplete transaction and mixed-generation writes. Never select a retired capability.

**Acceptance:** Inspect the complete archive membership and hashes, exercise both real readers and verify the original package set after recovery. Run Setup and native Bridge checks in isolated profiles. Keep the deployment, real workspaces, repository visibility and installation approvals unchanged. The exercise covers a cold lab with no concurrent client. It grants no authority to switch a real workspace or enable general rollback.
<!-- vaw:end -->
