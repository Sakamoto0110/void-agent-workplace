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
