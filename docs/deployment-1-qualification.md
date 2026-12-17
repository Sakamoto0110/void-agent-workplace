# Deployment 1 qualification

**2026-12-17 · Local integration with the owner hold in force**

The [plan](deployment-1-plan.md) covered one independent project and a coordinated release of the four Pixie projects. The [contract](../contracts/deployment/deployment.md) defines what the coordinator can do. Production commands expose inspection only. The [offline suite](../tests/Deployment/README.md) supplies the providers that exercised mutations.

The reference runtime was `53e227cbb9f9720241e23064a1d6ba7e30c36982`. The reviewed runtime revision was `232c40db5cf60e72b9503ec1096e7497e1c31d11`. The transition used 256 matching source files and the two preserved protection markers. The integration record pins the complete commit, tree, archive and observed runtime inputs separately. Only documentation and test harness changes follow that runtime revision in this delivery.

## What the rehearsal established

| Plan phases | Evidence | Observed result |
| --- | --- | --- |
| 01–03 | Separate Windows AppContainer, private registrations, local Git stores, stable artifact inventory | Preserved pending source edits outside the candidates. Verified 819 files from the existing stable snapshot. Remapped identities and approvals in the lab. |
| 04–07 | Policy, dependency, history, contention and Git tests | Rejected unsafe requests and stale workers. Passed 179 Git assertions including alternate integration strategies, multiple parents, conflicting work and lost responses. |
| 08 | Standalone project | Qualified release and recovery. A second request verified the restored generation. Tracked edits and untracked work survived process termination. |
| 09–11 | Four repositories, native baseline and effective adoption | The new set reached all five consumers. Restoring the previous set created generation 3 with the original generation 1 snapshot. Repeating rollback produced no additional generation. |
| 12 | 70 planned cases, two positive controls and 23 extra regressions | All 95 expected outcomes passed. The matrix included 43 completed rollbacks and 22 cases that correctly required reconciliation. |
| 13 | Six administrative views, action checks and blocked entry points | With Inspector red and three other projects green, publication stayed blocked. Exercised retry, recovery and stale request rejection. Removed frozen operations from both policy option lists. |
| 14–15 | Process termination and independent verification | Read Git objects, registry bytes, native history, effective consumers and preserved work independently of the coordinator's reported result. |
| 16 | Runtime and adapter rehearsal | Checked 12 lab registrations, 20 agent catalogs, fresh installation, mixed versions, interrupted replacement, restart, refresh and restoration of the prior runtime. |

## Why a matching Git tree was insufficient

The candidates used the four committed project heads and private test changes. The existing approved artifact set had a separate identity. Rebuilt the managed packages against the actual integrated commits. Reused the verified native build for the unchanged Engine input, repackaged the SDK and reran the consumer checks.

Seven of the eight publication payloads changed digest between candidate and integrated builds despite identical source trees. They were the six NuGet packages and the Editor archive. Only the SDK archive was byte-identical. The final approval and release used the integrated package digests. A check against a branch name, ABI or version alone would have missed the difference.

The native matrix covered authoring Release and Debug and shipping Release. It included the C++ SDK consumer, six native suites, 36 Inspector checks, 30 Editor scene checks and six negative controls. The Editor used a hidden graphics window. Restore regenerated an Editor lock file in the disposable export. Locked restore subsequently checked the isolated dependency set. The original Editor checkout was excluded from writes.

## Recovery behavior

In the interrupted run the controller stopped after one partial integration, after each of four simulated publications, during adoption and during Git compensation. The consumer barrier stayed closed while Editor was on the prior generation and the other four consumers had changed. Only the prior coherent set passed recovery verification. The run measured 82.68 seconds for recovery and an upper bound of 95.32 seconds for the closed interval. These measurements include local restarts and scheduling delays.

The separate successful delivery reached all five consumers, including Editor and the SDK consumer, before the intentional rollback. Its initial activation barrier was closed for at most 42.86 seconds. The verified workspace rollback took 49.99 seconds. The standalone recovery run measured 31.68 seconds. These are observations on the private machine, without a hosted CI queue.

The coordinator uses compensating commits and verifies ownership. It blocks when later work conflicts, history no longer proves the original effect or the consumer barrier was reopened unexpectedly. Refusing to guess is part of the acceptance criteria. Neither rollback nor installation transitions may retire a branch, release a checkout or invoke Worktree Closure.

## Limits and operation

Use `./vaw.ps1 deployment status -RepositoryPath <root>` for history and `deployment plan` for a read-only preview. Preserve the original legacy receipts. Keep the external deployment hold and the permanent retirement in place.

The runs exercised real local Git objects, builds, packages, baseline writes, propagation and fresh consumer processes. Hosted reviews, CI results, GitHub release publication and package registry behavior used offline substitutes. No public download can be recalled by this mechanism. Before any live deployment, qualify the provider against separately authorized destinations, check external visibility and recovery limits, and obtain explicit release of the owner hold. A local merge alone changes neither installed adapter selections nor the installed Setup binary.

The private evidence directory contains the revision manifest, failure history, receipts, resource measurements, UI captures and production comparisons. The generic tests are versioned. Private registrations, full logs and product artifacts stay outside this repository.
