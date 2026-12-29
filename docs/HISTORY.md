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
