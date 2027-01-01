# VAW planning history

<!-- vaw-tracking:1 -->

## VAW-H01

**Record ID:** VAW-H01
**Entry kind:** correction
**Scope:** vaw
**Date:** 20/12/2026 16:53 -03:00
**Work:** [VAW-R05](ROADMAP.md#documentation-policy)
**Retired report:** VAW-CR-R05-01
**Summary:** Reopen the human exercise in VAW-T10. Keep the pilot and the two agent handoffs complete.
**Reason:** The operator started the MCP server at an unregistered root. The separate inventory check could not demonstrate that the operator independently verified a participant.
**Evidence:** [Human verification](context-reinjection.md#human-verification) and [existing conversations](context-reinjection.md#existing-conversation-review).
**Limitations:** No live participant was observed at that root. The handoff exercise required no live pairing.

At planning baseline `a65a4e1`, VAW-R05 received report `VAW-CR-R05-01`
for completed children VAW-T14, VAW-T10 and VAW-T11. The report treated
the owner's attempt and the agent's inventory check as a single successful
human exercise. That attribution was incorrect. VAW-R05 remains active.

<!-- vaw:block id="VAW-H02" -->
## Documentation foundation outcome

**Record ID:** VAW-H02

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-010

**Date:** 28/12/2026 01:00 -03:00

**Work:** [VAW-R10](ROADMAP.md#documentation-foundation)

**Summary:** Eight documents now connect investigation, acceptance, execution and change history. A local projection supports exact reads.

**Reason:** A reader resuming an investigation needs one authoritative observation, its outcome and the applicable evidence.

**Planning baseline:** At de239be, plan adoption without overwrites, one report per confirmed defect, separate acceptance and attempts, scoped reads with stale data refusal and an isolated rehearsal on VAW.

**Outcome:** completed

**Acceptance:** VAW-CR-R10-01 consolidates VAW-T25 through VAW-T28. Placement was idempotent, original observations linked to reports, retries remained distinct and member records stayed isolated. The corrected snapshot passed the offline workflow.

**Evidence:** [Placement](VALIDATIONS.md#placement-and-idempotence), [investigations](VALIDATIONS.md#investigation-lifecycle), [range checks](VALIDATIONS.md#byte-range-qualification), [initial failure](VALIDATIONS.md#initial-workspace-rehearsal) and [replay](VALIDATIONS.md#workspace-and-vaw-replay).

**Limitations:** This is local source qualification. It covers disposable installations and reviewed VAW texts. No release, live adoption, workspace reconstruction or approval of another owner's data is implied.
<!-- vaw:end -->

<!-- vaw:block id="VAW-H03" -->
## Workspace composition outcome

**Record ID:** VAW-H03

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-011

**Date:** 28/12/2026 01:44 -03:00

**Work:** [VAW-R11](ROADMAP.md#workspace-composition)

**Summary:** A separate reviewed Git definition can reproduce the integration between independent projects and restore its own outputs.

**Reason:** Cloning member repositories alone can omit solution filters, package selections and native integration projects.

**Planning baseline:** At 7357cc7, use one workplace authority, independent origins and an explicit set of authored inputs. The owner selected direct preparation in place of the planned isolated trial.

**Outcome:** completed

**Acceptance:** VAW-CR-R11-01 consolidates VAW-T29 through VAW-T32. Project lists resolved on both direct preparations. Repeat runs preserved output identities and working changes. Recovery exercised interrupted writes and withdrawal of a shared consumer reference.

**Evidence:** [Authority](VALIDATIONS.md#authority-checks), [definition](VALIDATIONS.md#portable-input-checks), [initial failures](VALIDATIONS.md#initial-integration-checks), [replay](VALIDATIONS.md#direct-integration-replay) and [recovery](VALIDATIONS.md#composition-recovery).

**Limitations:** Direct source reuse and independent solution planning were checked. Remote availability, provisioning a new machine, product builds and distribution remain separate. A dirty checkout is development-only.
<!-- vaw:end -->

<!-- vaw:block id="VAW-H04" -->
## Portable workspace root outcome

**Record ID:** VAW-H04

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-012

**Date:** 29/12/2026 00:49 -03:00

**Work:** [VAW-R12](ROADMAP.md#portable-workspace-root)

**Summary:** The integration history can live at the workspace root. A reviewed documentation set can travel with the composition.

**Reason:** A sibling definition required a separate checkout and left readers without a shared entry point for cross-project decisions.

**Planning baseline:** VAW-T33 preserves prior commits, private governance, independent project origins and the ability to recover a partially completed transfer.

**Outcome:** completed

**Acceptance:** VAW-CR-R12-01 consolidates VAW-T33. Transfer and recovery checks passed, existing histories remained reachable and installed routing preserved the project identities. A clean local clone could inspect the reviewed inputs and repeat preparation without changes.

**Evidence:** [Root transition rehearsal](VALIDATIONS.md#root-transition-rehearsal) and [root history and routing](VALIDATIONS.md#root-history-and-routing).

**Limitations:** The clone rehearsal used local Git transport. Obtaining private dependencies on another machine, publishing changes and qualifying products are separate operations.
<!-- vaw:end -->

<!-- vaw:block id="VAW-H05" -->
## Local Bridge conversations

**Record ID:** VAW-H05

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-013

**Date:** 01/01/2027 03:06 -03:00

**Work:** [VAW-R01](ROADMAP.md#bridge-storage)

**Summary:** Use one local message store for the workspace and a separate store for each standalone project. Losing a store leaves unrelated owners available.

**Reason:** A shared conversation must remain available across authorized members without leaking into another installation.

**Planning baseline:** At the RC2 checkpoint, VAW-T01 through VAW-T03 cover ownership, local collection and migration on copies.

**Outcome:** completed

**Acceptance:** VAW-CR-R01-01 consolidates the technical result. Both directions worked across repositories. Same-name owners stayed separate. A missing or exchanged store denied access without falling back to a sibling. Integrated storage replay preserved that boundary.

**Evidence:** [Owner boundary](bridge-storage-boundary.md) and [stable checks](VALIDATIONS.md#stable-transition-replay).

**Limitations:** The proof used disposable owners and native peers. A saved pairing says nothing about current listening.
<!-- vaw:end -->

<!-- vaw:block id="VAW-H06" -->
## Data and recovery

**Record ID:** VAW-H06

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-014

**Date:** 01/01/2027 03:06 -03:00

**Work:** [VAW-R02](ROADMAP.md#vaw-data)

**Summary:** Trace an operation, inspect the limits of usage counts, rebuild local views and verify a separate recovery copy.

**Reason:** Operators need a verifiable recovery path without collecting private conversations at the machine router.

**Planning baseline:** At the RC2 checkpoint, VAW-T13, VAW-T04 and VAW-T05 cover usage evidence, catalogs, filtered exports and cold recovery.

**Outcome:** completed

**Acceptance:** VAW-CR-R02-01 consolidates the technical result. The isolated trace, catalog reconstruction, usage reconciliation, filtered inspection and recovery passed. Instance checks also exercised interrupted directory exchanges and preserved ownership.

**Evidence:** [Data evidence](data-recovery-review.md) and [stable checks](VALIDATIONS.md#stable-transition-replay).

**Limitations:** This accepts the technical checks. Continuous collection, billing claims, owner review of laboratory views and production adoption are outside the stable scope.
<!-- vaw:end -->

<!-- vaw:block id="VAW-H07" -->
## Scoped documentation search

**Record ID:** VAW-H07

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-015

**Date:** 01/01/2027 03:06 -03:00

**Work:** [VAW-R03](ROADMAP.md#documentation-search)

**Summary:** Find an exact declaration with its source, heading and revision. Search only authorized repositories and check for stale or unavailable documents.

**Reason:** A reference is useful only if the reader can identify its owner and verify the current source.

**Planning baseline:** At the RC2 checkpoint, VAW-T06, VAW-T08 and VAW-T09 cover scoped indexing, exact lookup and bounded retrieval.

**Outcome:** completed

**Acceptance:** VAW-CR-R03-01 consolidates the technical result. All exact identifiers ranked first. Repeated indexing, scope checks, stale input and access loss passed. The release accepts scoped lookup with the recorded ranking limitation.

**Evidence:** [Search review](search-review.md) and [ranking cases](ISSUES.md#four-paraphrases-miss-their-expected-section).

**Limitations:** Four unseen paraphrases missed the first five positions. Semantic search and a general recall guarantee remain outside this acceptance.
<!-- vaw:end -->

<!-- vaw:block id="VAW-H08" -->
## Documentation handoff

**Record ID:** VAW-H08

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-016

**Date:** 01/01/2027 03:06 -03:00

**Work:** [VAW-R05](ROADMAP.md#documentation-policy)

**Summary:** Use a shared decision and revision when moving a task between a reader, Codex and Claude. Recheck the source before resuming.

**Reason:** Conversation history alone cannot establish current policy, identity or a live listener.

**Planning baseline:** At the RC2 checkpoint, VAW-T14, VAW-T10 and VAW-T11 cover the VAW pilot, its corrected human review and both handoff directions.

**Outcome:** completed

**Acceptance:** VAW-CR-R05-02 consolidates the technical result. The owner closed the VAW pilot with the original limitation recorded. Both existing conversations recovered equivalent fields from smaller packets. The replay rejected stale evidence and a changed decision.

**Evidence:** [Pilot decision](context-reinjection.md#t10-decision), [handoffs](context-reinjection.md#existing-conversation-review) and [original correction](#vaw-h01).

**Limitations:** The first human exercise needed clarification. Independent first-use success, a live participant at the original root and account quota savings remain unverified.
<!-- vaw:end -->

<!-- vaw:block id="VAW-H09" -->
## Release notes

**Record ID:** VAW-H09

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-017

**Date:** 01/01/2027 03:06 -03:00

**Work:** [VAW-R06](ROADMAP.md#changelog)

**Summary:** Read a concise description of each change while retaining the build identity and supporting records privately.

**Reason:** Reviewers need to connect user-visible effects with the correct artifacts without disclosing local evidence.

**Planning baseline:** At the RC2 checkpoint, VAW-T12 covers a readable draft, a private evidence mapping, reversals and distinct builds.

**Outcome:** completed

**Acceptance:** VAW-CR-R06-01 consolidates the technical result. The release-note tests reconciled 256 synthetic entries under 12 themes. Local Git tests distinguished the user-visible effect from the internal merge and rejected invalid ranges.

**Evidence:** [Release note review](release-notes-review.md), [release tests](../tests/ReleaseNotes.Tests.ps1) and [history tests](../tests/ChangelogHistory.Tests.ps1).

**Limitations:** Acceptance covers the drafting and reconciliation tools. An external publication receipt and approval of a future public format are independent.
<!-- vaw:end -->

<!-- vaw:block id="VAW-H10" -->
## Documentation inventory

**Record ID:** VAW-H10

**Entry kind:** closure

**Scope:** vaw

**Change ID:** VAW-EVENT-018

**Date:** 01/01/2027 03:06 -03:00

**Work:** [VAW-R07](ROADMAP.md#documentation-migration)

**Summary:** Follow a reference through a document change, access loss and restoration. Preserve original identifiers and keep the previous approved sources available.

**Reason:** Readers must be able to detect old results and withhold a partial handoff.

**Planning baseline:** At the RC2 checkpoint, VAW-T15 through VAW-T18 cover inventory, initialization, workflow changes and a workspace rehearsal.

**Outcome:** completed

**Acceptance:** VAW-CR-R07-01 consolidates the technical result. Two clean snapshots each reported 129 entries with no notices at dc83bca. The workflow withheld stale and revoked handoffs, delivered to two recipients after restoration and withheld removed inputs. The earlier workspace exercise covered an independent document system.

**Evidence:** [Workspace rehearsal](search-review.md#workspace-rehearsal), [scope correction](ISSUES.md#release-guide-inventory) and [workflow replay](../tests/DocumentWorkflow.Tests.ps1).

**Limitations:** A live adoption still requires an approved mapping and inventory for its own roots. Counts depend on the tested revision.
<!-- vaw:end -->
