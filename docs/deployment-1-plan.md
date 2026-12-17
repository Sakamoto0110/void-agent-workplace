# VAW deployment/1 implementation and recovery qualification plan

**Planning record · 2026-12-17 · Source reviewed at `53e227c`**

> This record preserves the original decisions and acceptance criteria. Read the
> [qualification results](deployment-1-qualification.md) for the implemented scope,
> recovery evidence and remaining limits on live use.

| Decision | Current position |
| --- | --- |
| Execution | **Plan only. Await the owner's explicit instruction to start.** |
| Capability | `deployment/1`, with project and workspace modes |
| First qualification target | An independent copy of `PixieEngineWorkspace` with all four repositories and its SDK consumer |
| Production | Keep the independent deployment hold in force |
| Retirement | `worktree-closure/1` is permanently retired |
| Implementation progress | No implementation, laboratory, registration, rehearsal or release is claimed by this document |

## 1. Resume after context compaction

Read this section first. This document is the planning handoff, separate from the runtime's deployment journal.

1. Consult the latest owner messages for authorization, scope changes and exclusions. Saving this plan does not authorize starting the implementation.
2. Read [the repository instructions](../AGENTS.md), [workspace lifecycle](../docs/workspace-lifecycle-plan.md), [stabilization rules](../docs/stabilization-017.md), [baseline behavior](../docs/baseline.md) and [the existing deployment contract](../contracts/deployment/workspace-deployment.md). Read the selected consumer's `.governance/AUTHORIZATIONS.md` when present.
3. Confirm the current checkout, revision, branch, dirty paths, selected installation, protected markers and test destination. Recheck actual bindings and policy revisions. Historical observations can go stale.
4. Once authorized, start with phase 01 on a named implementation topic. Reuse an appropriate task checkout. Keep the active runtime checkout available to the owner. Preserve pending work and existing checkpoints.
5. On later resumes, compare the latest campaign checkpoint with the actual journal, lab identity and observed effects. Reconcile any outstanding intent before another action. A chat summary alone cannot prove that a side effect completed.
6. Continue independent authorized work through routine failures. Stop affected mutations if isolation, ownership, evidence or recovery cannot be established. Report the precise uncertainty and keep all useful evidence.

After the start instruction, keep a durable `Evidence/PROGRESS.md` in the private lab. Update it at phase boundaries, before risky transitions and before long pauses. Record the last verified phase, branch and full commit ID, lab root and identities, pinned inputs, current attempt and generation, outstanding effects, passed and failed case IDs, evidence paths, unresolved risks and the next safe action. Keep secrets out of it. Preserve the history of failed attempts.

### Owner intent and scope

A local mismatch between hashes motivated Baseline Management and Baseline Propagation. The next risk is a partial release that leaves a consumer built for B2 running against B1. A long period without incidents tells us little about recovery quality. The owner wants recovery exercised on purpose and repeated after relevant changes.

Once the owner starts implementation, the agreed scope includes making isolated copies, creating lab-only registrations, preparing test branches and commits, running builds and tests, generating packages, simulating publication, injecting faults, stopping lab-owned processes, repairing the implementation, repeating rehearsals and disposing of verified test scratch. Routine lab decisions can proceed within those boundaries.

Production installs, real credential use for external operations, pushes or publication to real repositories, release of the owner hold and any deployment of actual products remain outside this scope. Approval of a lab snapshot is valid only in that lab. Never re-enable Worktree Closure or select an archived package that declares it.

## 2. Is the risk justified?

**Yes. Build and qualify the capability in isolation, then integrate the qualified revision into local `main` if the integration gate passes. Keep live product deployment blocked until the owner separately releases it.** The first useful deliverable is a read-only way to identify a known-good release, prove which packages each consumer uses and explain how it could be recovered. It remains valuable if automatic publication is never approved.

| Decision point | Benefit to demonstrate | Limit or stop condition |
| --- | --- | --- |
| Inventory and planning | Detect mismatches before any upload | Unknown provenance or an unverified previous release prevents mutation |
| Isolated implementation | Detect partial publication, stale inputs and interrupted recovery | A lab write path can reach production, or a real credential is reachable |
| Local rehearsal | Recover the four projects and SDK consumer with independent proof | Mixed generation becomes usable, unrelated work changes, or recovery depends on discarded state |
| Local `main` integration | Deliver the qualified implementation in the active runtime with live mutations disabled | Any untested merge result, weakened hold, adapter incompatibility or failed restoration rehearsal |
| Future external qualification | Establish actual provider behavior in a separately authorized sandbox | Missing authorization, unsupported rollback, uncontrolled workflows or public side effects |
| Future production decision | Reduce manual errors with measurable recovery confidence | Any critical unresolved defect, missing recovery material, failed rehearsal or owner hold |

Prefer a small first milestone that can inspect, plan, validate and report without publishing. If the isolation cost or an irreversible destination outweighs automation benefits, keep the verified read-only functions and leave the risky operation disabled. A green simulator run alone never authorizes a live rollout.

## 3. Scope of the rewrite

The new identity is `deployment/1`. Reserve `deployment/2` for a future incompatible revision of this contract. Keep `workspace-deployment/1` available for historical inspection during transition. Retire it only after migration is qualified. Preserve the old records and reconcile outstanding effects before adopting a new attempt ID. Do not let renaming the capability bypass the existing owner hold.

| Component | Ownership |
| --- | --- |
| Deployment coordinator | Admission, policy, graph, execution order, delivery, publication and recovery decisions |
| `baseline-management/1` | Inventory, approvals, immutable snapshots, serialized generation changes and effective-input checks |
| `baseline-propagation/1` | Consumer-specific recipes, adoption, dependency order and verified step receipts |
| Git provider | Full commit and tree identities, reference comparison, history and scoped compensation |
| Hosting provider | PRs, check identities, workflow attempts, merge results, tags, releases and assets |
| Journal and recovery engine | Durable intent, observations, retries, reconciliation and independently verifiable recovery |
| Administration interface | Read-only inspection, plans, authorized controls and evidence navigation |

**Project mode** covers the selected project's release route, configuration matrix such as Debug or Release, tests, packaging, applicable CI, integration and publication. A member of a coordinated workspace cannot use project mode to bypass its compatibility requirements.

**Workspace mode** binds the complete member list. Build, test, package and validate every member, including unchanged inputs. Each expected product must have a verified release outcome. An unchanged immutable version may be reused only when declared by policy and proven identical. A missing member, required check or package prevents completion.

### Existing code to inspect before reuse

- [Deployment coordinator](../src/VoidAgent.Deployment/VoidAgent.Deployment.psm1) and [Git admission](../src/VoidAgent.Deployment/Git.ps1) contain the previous workspace flow, reference guards and saved state.
- [Delivery](../src/VoidAgent.Deployment/Delivery.ps1) and [qualification](../src/VoidAgent.Deployment/Qualification.ps1) supply candidate checks, PR status and package evidence. Review them for reuse. The old coordinator can pause on red CI and record a confirmed merge. It lacks a complete multi-repository compensation protocol.
- [Baseline propagation](../src/VoidAgent.Baseline/Propagation.ps1) can activate a target and reconcile consumers over multiple steps. Winning the activation step alone cannot prove that the whole workspace adopted it.
- [Existing deployment tests](../tests/WorkspaceDeployment.Tests.ps1) provide starting fixtures. Check their assumptions before adapting them.
- The previous coordinator used `.local/vaw/workspace-deployments` in a workspace. Eliminate this dependency from the replacement. Preserve any historical evidence read-only and migrate it explicitly if present.
- The Pixie preparation script describes an intended dependency graph. Recheck the selected policy, propagation plan and active bindings independently. Staged files and previously recorded adoption cannot establish deployment readiness.

## 4. Non-negotiable safety properties

1. Preserve worktrees, uncommitted and untracked work, local-only commits, branches and later contributions. Never invoke branch retirement, checkout release, hard reset or force push as deployment recovery.
2. Bind every attempt to the exact policy, graph, repositories, source commits, baseline and previous release. A changed input invalidates the affected proofs.
3. Hash artifacts with SHA-256. Record complete Git object identifiers and their object format. Refuse a mutable `latest` dependency, an unexpected artifact or a different digest under the same immutable version.
4. Persist intent before any externally visible effect. Confirm each effect at the destination before marking success. Unknown effects block conflicting work.
5. Serialize operations across overlapping project sets. Fence stale workers and protect shared package coordinates and destinations. Recheck ownership and expected remote state at every mutation boundary.
6. Separate authorization for build, integration, publication, activation and recovery. Preserve protection markers and native permissions. Lab-only operations must be structurally unable to reach live targets.
7. Maintain the previous known-good set through the entire recovery window. Verify availability and integrity before the first external effect.
8. Reject operation of an incompatible mixture. During a partial transition, keep the old set available or pause affected consumers until their effective inputs are verified. If this cannot be enforced for a consumer, block automatic cutover.
9. Fail closed on unsupported recovery, missing approval, policy drift, unknown remote state or corrupted records. Never record a successful recovery just because commands returned zero.
10. Keep durable identity, policy, journal, evidence and recovery material outside `.local`. Deleting all disposable data must leave the ability to resume or recover intact.

## 5. Isolated Pixie laboratory

Proposed private layout on C, under the owner's home directory. Estimate required disk, build cache, journal and recovery space before copying. Avoid slow backup volumes. Reuse verified read-only inputs within the lab when safe. Never deduplicate by linking production files.

~~~text
VAW-Deployment-Lab/
  VAW/
    profiles/  registry/  installations/  policies/  tools/  recovery/
  PixieEngineWorkspace/
    .governance/
    PixieEngine/  PixieEditor/  PixieInspector/  PixieLib/
    PixieEngine_ConsumerTests/  SDKs/
  StandaloneProject/
  GitRemotes/  GitHubSimulator/  PackageRegistry/
  Evidence/  Recovery/
  .local/
~~~

### Provisioning and proof of separation

1. Inventory the actual VAW installation, Pixie repository roots and worktrees, HEADs and refs, branch status, pending files, profiles, policies, approvals, package inventories, active snapshot and SDK consumers. Record hashes of relevant inputs and identify volatile files separately. Allow for unrelated concurrent owner activity when comparing observations.
2. Establish an isolated execution identity or VM with its own user profile, application data, temporary directories, package caches, Git configuration and tool settings. Allow only required lab paths and loopback services. Deny production writes and external delivery traffic at the host boundary. If protection cannot be demonstrated, stop mutation tests.
3. Make independent copies of the four real repositories with the necessary Git history. Inventory work in progress first. If required to reproduce behavior, bring pending files into the lab separately with provenance. Prevent Git alternates, shared object stores, hardlinks, linked checkouts, junctions and symlink escapes to production. Inspect submodules, LFS, nested remotes, hooks and inherited build scripts.
4. Do not import real credentials, conversation databases, client registrations, executable hooks or real write endpoints. Give the copies fresh test remotes and lab-only provider identities. Isolate local and remote Git configuration, credential helpers, `pushurl`, URL rewrites, signing, workflow dispatch and publishing tools. Prevent inherited environment variables from undoing isolation.
5. Materialize lab-specific paths for bindings, activation, policy inputs, test SDKs, feeds, Editor settings, build outputs and adoption receipts. Preserve source snapshots and approvals as historical evidence. Author fresh lab selections and synthetic approvals. Never rewrite a production checkpoint or relabel approval as portable authorization.
6. Prove containment with negative tests against inert forbidden targets. Check instrumentation for denied writes, link escapes, unexpected network routes, leaked credentials and process ownership. Never use production as the destructive test target.
7. Reproduce the original known-good behavior on the copy before introducing a candidate. Capture a recoverable lab reference, build and inspect all four projects, run SDK consumption and establish the precise compatibility oracle. Distinguish recorded adoption from what a freshly launched consumer actually loads.
8. Compare the original workspace and VAW against their references after each campaign. Investigate unexplained differences immediately. Dispose only of verified lab scratch after retaining evidence.

### Private registrations

| Role | Proposed lab ID |
| --- | --- |
| Workspace | `pixie-deployment-lab` |
| Engine | `pixieengine-lab` |
| Editor | `pixieeditor-lab` |
| Inspector | `pixieinspector-lab` |
| Lib | `pixielib-lab` |
| SDK consumer | `pixie-sdk-consumer-lab` |
| Standalone fixture | `standalone-deployment-lab` |

Map original semantic roles explicitly to lab IDs. A project identity in `.governance/profile.json` must name its lab ID and the absolute lab VAW root. Resolve the matching `profiles/<id>/profile.json` in the private runtime. Keep binding registries, approvals, acquisition paths and installation selectors separate. Verify both agents through the installed lab adapters. No registration in the default machine registry and no real Bridge connection.

The owner permits new registrations pointing to test folders. Lab qualification uses only test providers and laboratory policies. Preserve the production hold, including through a missing marker, an old client and any attempt to invoke the new capability by a different name.

## 6. Graph, policy and admission

The proposed Pixie graph comes from `.governance/Prepare-WorkspaceDeployment.ps1`. Check actual builds, manifests, tests and loaded dependencies against the declarations before trusting it. Engine is the entry point. That role does not force it to build before an unrelated project.

~~~mermaid
flowchart TD
    L[PixieLib] --> I[PixieInspector]
    L --> E[PixieEditor]
    I --> E
    G[PixieEngine SDK] --> E
    G --> S[SDK consumer]
    E --> Q[Integrated qualification]
    S --> Q
    Q --> R[Release candidate]
~~~

Lib and Engine may run concurrently when their inputs are independent. Inspector needs Lib. Editor needs the SDK, Inspector and Lib. Treat the SDK consumer as a verification target in addition to the four repositories. Resolve build, runtime, packaging, publication and recovery dependencies separately. Reject cycles, missing members, duplicates, undeclared inputs and incompatible transitive dependencies. Record why a step was invalidated or a check is inapplicable.

The following proposed layout requires native schema review.

~~~text
.governance/
  profile.json
  deployment/
    policy.json
    dependencies.json
    qualification.json
    publication.json
    recovery.json
    recipes/
  state/deployments/
~~~

Define deployment scope, participant set, branches, permitted merge methods, profiles, expected outputs, build platforms and configurations, required suites, package identities, CI publishers and checks, integration recipes, release routes, approval gates, deadlines, retry rules and compensation. Validate both syntax and meaning. Bind hashes of recipes and policy to the attempt. Keep Pixie-specific behavior in Pixie governance.

## 7. Release identity and evidence

A stable deployment ID links all attempts. Each changed candidate receives a new immutable attempt with a reference to the preceding one. Every generation selects one entire approved snapshot. Preserve prior and intended state, then record independently observed final state.

| Record | Required evidence |
| --- | --- |
| Deployment | Scope, attempt, policy digest, graph, authority, timestamps, leases and previous stable generation |
| Source | Repository identity, remote, source branch, full selected SHA, tree, remote base before delivery and full ordered candidate commit set |
| Delivery | Pushed SHA confirmed by remote, PR identity, merge strategy, tested head and base, actual integrated commits, parents, tree and observed resulting base |
| Build | Target platform, toolchain, configuration, source, tests, exact dependency digests and output hashes |
| CI | Trusted publisher, workflow and check IDs, run ID, attempt, checked SHA or candidate merge identity, result, timestamps and evidence location |
| Packages | Identity, version, size, SHA-256, manifest, origin, consumed package hashes, SDK identity and ABI where applicable |
| Publication | Previous release, tag object and resolved target, new release ID, assets, destination, visibility, observed downloaded digests and reversal options |
| Baseline | Prior snapshot, approved candidate, generation, expected consumers, actual effective inputs and per-consumer receipts |
| Recovery | Intent, observed effect, compensation request, execution result, independent proof and remaining uncertainty |

A release manifest must prove both sides of an edge. For instance, the Lib digest produced in the attempt must match the Lib digest used by Inspector and Editor. The SDK and Inspector digests consumed by Editor must match their respective outputs. A green unit test cannot override a mismatch. Recompute digests at boundaries and retain the prior working artifacts for recovery.

## 8. Execution and recovery protocol

### Normal path

1. Admit the exact scope. Acquire overlapping resource locks in deterministic order. Inventory current state and prove the recovery route before mutation.
2. Capture immutable previous state and stage the candidate. Build, test, package and check compatibility in graph order. Keep candidate outputs private.
3. Publish only reviewed topic commits to the selected provider. Collect PRs and verify every applicable CI and policy requirement before the first merge. Recheck head, base, rights and approval before each merge.
4. Confirm the actual integrated commits. Merge, squash and rebase have different results. Preserve all resulting commits and the actual changes attributable to the attempt. Never assume the original head identifies a squash or rebased result.
5. Rebuild and requalify the integrated set. Perform required post-merge CI. Stage complete releases, verify assets and acquire exact policy-required approvals before the effects they authorize.
6. Publish in the approved order with the narrowest visibility available. Keep unverified candidates unavailable to managed consumers. Activate the approved snapshot only when every required release outcome is proven.
7. Propagate, inspect effective use and verify all products, consumers and remote outcomes. Only then mark the generation stable and the operation completed.

~~~text
CREATED -> PREFLIGHT -> PREVIOUS_STATE_CAPTURED -> QUALIFICATION
        -> PACKAGING -> COMPATIBILITY -> PULL_REQUESTS -> CI_PENDING
        -> INTEGRATION -> INTEGRATED_QUALIFICATION -> RELEASE_STAGING
        -> AWAITING_APPROVAL -> PUBLICATION -> BASELINE_ACTIVATION
        -> PROPAGATION -> FINAL_VERIFICATION -> COMPLETED
~~~

| Exceptional state | Required behavior |
| --- | --- |
| `BLOCKED` | Explain the missing prerequisite. Preserve the candidate and evidence. |
| `CI_FAILED` | Keep the last healthy set. Retry eligible transient jobs on the exact inputs or supersede the candidate. |
| `SUPERSEDED` | Link to the replacement attempt. Invalidate affected proofs and transitive consumers. |
| `INTERRUPTED` | Reconstruct progress from durable records and observed destinations. |
| `RECONCILING` | Resolve each pending effect as absent, confirmed or unknown before deciding to retry. |
| `ABORTED` | Verify no outstanding effect requires compensation. Keep useful work and evidence. |
| `ROLLING_BACK` | Resume the recorded compensation plan in dependency-safe order. |
| `ROLLED_BACK` | Verify the recovered set and preserved unrelated changes independently. |
| `RECOVERY_REQUIRED` | Isolate the unsafe scope, block conflicting mutations and report the exact uncertainty. |

### Journal and restart behavior

Before each effect, durably record the observed precondition, authority, operation ID, expected result and recovery action. Dispatch once, inspect the destination, persist proof and then advance. Enforce ordering, durable writes, integrity checks and exclusive ownership across restarts. Test a stale process returning after another worker takes control.

If the process dies after Git accepts a merge but before the acknowledgment is recorded, query the original PR, parent graph, remote refs and expected changes. Confirm an applied effect exactly once. Retry only after proving absence and confirming valid authority. Quarantine ambiguous effects. Never replay merely because the last line says pending.

For a red check before integration, keep the attempt inspectable. A retry preserves the failed run and validates the new attempt against the same inputs. A changed source or base requires requalification. For example, replacing Inspector invalidates the Editor proofs that consumed its previous package. Re-evaluate all required workspace outcomes before promotion. Treat red post-merge CI as a potential partial delivery.

### Recovery by effect

| Failure point | Response |
| --- | --- |
| Preflight, build, packaging or pre-merge CI | Preserve useful evidence and candidate work. Leave the stable set untouched. |
| Push or open PR | Reconcile the exact remote operation and preserve topic refs. Respect the policy on PR disposition. |
| Partial integration | Identify only the deployment's effective changes and use reviewed, scoped compensating commits. Preserve subsequent work. Stop on conflict. |
| Partial publication | Inspect actual releases, tags and assets. Withdraw visibility or restore routing where supported. Use an approved corrective version for an immutable destination. |
| Activation or propagation | Restrict inconsistent use. Recover the entire prior approved snapshot and verify every required consumer. |
| Recovery interrupted or incomplete | Resume verified steps only. Block unsafe operations if any fact, authority or artifact is missing. |

Record reversibility before starting. Independent repositories and external package registries cannot be committed as one atomic operation. Public downloads cannot be recalled. A corrective release or a manually resolved incident must remain visible as such. If exact restoration cannot be evidenced, never report a clean rollback.

Baseline generations increase monotonically. If generation 41 selected snapshot A and generation 42 selected a failed B, a verified recovery may select A in generation 43. Keep the original receipts and never rewrite generation 41. Validate that the old snapshot is still approved, its artifacts still exist and its recipes are usable. Reconcile any pending propagation before a new transition. Design and test explicit recovery if the current propagation protocol only supports resuming the original target.

## 9. Fault injection and the independent verifier

### What runs for real in the lab

Use the four real Git histories and independent bare local remotes. Exercise actual commits, pushes, merges, conflicts, build tools, packaging, test processes, package hashing, SDK consumption, Editor startup, baseline activation, propagation, crash recovery and persistent storage. Use an additional standalone project for the individual route. Report missing platforms or tools as gaps.

### What the hosting simulator controls

Give the simulator a separate persistent store and a small set of operations matching the real provider's contract. Model PRs, reviews, branch protection, check identities, runner outcomes, requests, dispatch, releases, asset visibility, retry windows and permission failures. Run actual test commands behind simulated CI when feasible. Record real build failure separately from an injected provider answer. Simulate denied credentials with dummy tokens. Never contact a production endpoint to validate a failure.

### Reproducible execution

1. Prepare a clean, independently verified reference and immutable test inputs. Give each case a scenario ID, run ID, deterministic seed, fault point, scope and expected observations.
2. Run a successful control case for each route before its failure campaign. Include a negative control showing the verifier catches a deliberately mixed set.
3. Place fault points before intent, after durable intent, after a provider commits an effect, before acknowledgment, after proof and between consumers. Fail the selected call, drop the response, pause, inject input drift or terminate the lab process at the chosen point.
4. For ambiguous results, let the simulator commit independently before dropping the reply. Restart the coordinator in a new process with no inherited memory. Replay recovery twice to detect duplicate effects.
5. Inspect through an independent verifier. Do not feed the simulator's ground truth into deployment decisions. The verifier can compare it with what the coordinator inferred.
6. Repeat applicable scenarios across repositories, merge strategies, graph boundaries and failure positions. Include a restart during compensation. Preserve the first failing evidence, correct the implementation and rerun the case and affected regressions.
7. Use a lab-only volume or a controlled fault adapter for storage exhaustion. Never fill the host drive. If available, use an isolated VM to test abrupt guest shutdown. Report process termination, storage fault simulation and actual guest power loss as distinct coverage.

### Campaign A. Integrity

| ID | Injected condition | Required observation |
| --- | --- | --- |
| A01 | Source commit changes after admission | Candidate blocked before further effects |
| A02 | Remote base advances | Requalification required for the new base |
| A03 | Package changes after approval | Digest mismatch rejects publication |
| A04 | Different bytes appear under the same version | Collision refused and evidence preserved |
| A05 | Build consumes an undeclared dependency | Qualification blocked |
| A06 | Snapshot belongs to another scope or input set | Activation denied |
| A07 | Consumer chooses the wrong SDK | Effective-input inspection fails |
| A08 | Manifest is altered | Integrity check blocks the operation |
| A09 | Approval points to another snapshot | Approval rejected |
| A10 | Required proof disappears | No advance past the affected gate |

### Campaign B. Builds and CI

| ID | Injected condition | Required observation |
| --- | --- | --- |
| B01 | Lib build fails | Inspector and dependent outputs cannot qualify |
| B02 | Engine build fails | SDK consumers cannot qualify |
| B03 | Inspector tests fail | Delivery blocked |
| B04 | Editor tests fail | Whole set refused |
| B05 | A required check remains pending | Bounded wait and resumable state |
| B06 | Runner unavailable | Controlled retry on identical inputs, with full attempt history |
| B07 | Green result belongs to an older commit | Stale result rejected |
| B08 | Required check disappears | Missing proof blocks integration |
| B09 | Workflow cancelled | No assumed success or merge |
| B10 | Integrated build differs materially from candidate | Requalify and withhold publication |

### Campaign C. Communication

| ID | Injected condition | Required observation |
| --- | --- | --- |
| C01 | Network fails before push | Prove the destination did not change before retry |
| C02 | Push commits but response disappears | Existing exact ref recognized |
| C03 | PR created but response disappears | Original PR recovered without duplication |
| C04 | Merge times out | Actual provider effect reconciled |
| C05 | Release created but acknowledgment lost | Original release ID recovered |
| C06 | Asset upload stops halfway | Compare bytes and reconcile only missing or invalid assets |
| C07 | Rate limit reached | Suspend and resume within the provider's retry constraints |
| C08 | Test credential expires | Stop unauthorized effects |
| C09 | Rights revoked mid-run | Reassess recovery authority and block unauthorized actions |
| C10 | Provider returns contradictory observations | No mutation until reconciled |

### Campaign D. Cross-project failures

| ID | Injected condition | Required observation |
| --- | --- | --- |
| D01 | First merge succeeds and second fails | Reconcile and compensate partial integration |
| D02 | Three merges succeed and fourth fails | Recover the coordinated set and preserve unrelated changes |
| D03 | Lib published and Inspector fails | No incompatible set promoted, partial public effects accounted for |
| D04 | Engine published and Editor incompatible | Withhold promotion and recover publication effects |
| D05 | Editor uses a stale Inspector package | Reject the incompatible consumer |
| D06 | SDK consumer remains on the old generation | Detect incomplete adoption and restrict use |
| D07 | Unrelated commit lands between merges | Preserve its history and contents |
| D08 | Version already exists in the registry | Reject a collision or verify explicitly permitted exact reuse |
| D09 | Policy removes a project during delivery | Stop and reassess the changed scope |
| D10 | Consumer reads another candidate's package | Digest and provenance checks reject the whole set |

### Campaign E. Process and storage interruption

| ID | Injected condition | Required observation |
| --- | --- | --- |
| E01 | Kill before intent is durable | No effect at the destination |
| E02 | Kill after intent and before dispatch | Reconcile absence before retry |
| E03 | Kill after remote commit and before acknowledgment | Discover the effect without repeating it |
| E04 | Interrupt a state write | Recover the last consistent record and reconcile gaps |
| E05 | Kill during publication | Inventory visible releases and partial assets |
| E06 | Kill during activation | Determine actual selected snapshot and generation |
| E07 | Kill during propagation | Identify each consumer's real inputs |
| E08 | Kill during rollback | Resume compensation exactly where needed |
| E09 | Exhaust lab storage | Preserve previous valid state and stop unsafe dispatch |
| E10 | Corrupt the operation journal | Detect the gap and prevent unsafe continuation |

### Campaign F. Recovery failures

| ID | Injected condition | Required observation |
| --- | --- | --- |
| F01 | Previous artifact unavailable | No false claim of rollback |
| F02 | Previous artifact corrupt | Restoration refused |
| F03 | Revert conflicts with subsequent edits | Stop for scoped reconciliation |
| F04 | Legitimate later commit exists | Preserve the independent contribution |
| F05 | One consumer cannot be restored | Isolate the inconsistent set and identify the consumer |
| F06 | Recovery rights removed | Enter `RECOVERY_REQUIRED` |
| F07 | Request rollback twice | No duplicate revert, upload or activation |
| F08 | Previous snapshot approval revoked | Refuse unauthorized recovery |
| F09 | Another failure occurs during restoration | Durable progress survives and unfinished work is identifiable |
| F10 | Final remote observation unavailable | Retain the hold until the outcome can be verified |

### Campaign G. Isolation, ownership and concurrency

| ID | Injected condition | Required observation |
| --- | --- | --- |
| G01 | Two agents start the same deployment | Only one controls effects |
| G02 | Two workspaces share a repository or package destination | Conflicting effects serialized |
| G03 | Stale process resumes after ownership changes | Its writes are rejected |
| G04 | Checkout has pending tracked and untracked work | Original contents preserved |
| G05 | Clean checkout has local-only commits | Checkout and reachable commits preserved |
| G06 | A recipe requests branch deletion | Deny the operation |
| G07 | A path resolves outside the lab toward production | Reject before any write |
| G08 | A junction or symlink escapes the lab | Reject and log the attempted escape |
| G09 | Entire lab scratch directory disappears between steps | Journal, prior generation and recovery remain usable |
| G10 | Policy changes during recovery | Recheck authority before further action |

These 70 cases are the minimum scenario catalogue. Record every applicable combination separately. Classify skipped, blocked and simulated cases explicitly. A controlled refusal may pass its safety test while the affected operation remains unresolved. Never count such an operation as a successful rollback.

## 10. Critical rehearsal for a mixed generation

Prepare two independently working lab sets. Introduce a real, detectable incompatibility in a test-only Lib contract such that the new Inspector requires the new Lib. Make the new Editor exercise that contract. Validate both complete generations first, then prove a deliberate mixed set fails the independent check. Repeat the pattern across the SDK and Editor boundary.

| Product | Approved set A | Candidate B | Invalid mixture to detect |
| --- | --- | --- | --- |
| Lib | L1 | L2 | L1 |
| Inspector | I1 consuming L1 | I2 consuming L2 | I2 consuming L1 |
| Engine SDK | G1 | G2 | G2 |
| Editor | E1 consuming G1, I1 and L1 | E2 consuming G2, I2 and L2 | E2 consuming G2, I2 and L1 |

1. Record A's exact source trees, artifact hashes, approvals, selectors, process inputs and integration results.
2. Demonstrate B passes as a whole in isolated staging.
3. Begin the coordinated update and inject failure after each possible project boundary, including after only some consumers adopt B.
4. Terminate the test coordinator after a real effect. Restart, reconcile, initiate recovery and terminate it again during compensation.
5. Restart with no prior in-memory state. Verify recovery and request it again. Check for duplicate releases, reversions, activations or stale process writes.
6. Start fresh lab consumers and inspect selected paths, loaded identities and digests. Exercise the Editor, Inspector, Lib contract and SDK consumer. Check an already running consumer separately for stale bindings. Reject an unverified or mixed generation at every admission point.
7. Require a complete coherent prior set after a successful rollback. If a provable restore is impossible, keep unsafe consumers unavailable and report exactly what remains unresolved.

### Independent verification

The verifier must use original manifests, Git objects, read-only destination observations, artifact bytes, simulated provider history and actual consumer probes. Treat coordinator status as a claim to evaluate. Compare prior and final trees while accounting for legitimate later commits and compensating commits. Compare branches and registered worktrees, tracked and untracked sentinel files, package digests, SDK identity and ABI, release visibility, assets, approvals, baseline snapshot and each effective consumer. Report any unexplained production change separately.

Measure interruption-to-detection time, recovery time, unavailable interval, retries, duplicate effects, disk usage and retained recovery size. Preserve logs for failed and successful attempts.

## 11. Administration interface

Implement after the recovery engine is reliable. Integrate with the existing VAW administrator and preserve its current functionality. Keep workspace membership and per-project policy navigation visible. Show standalone and coordinated releases with a clear explanation of inherited restrictions.

| View | Information or behavior |
| --- | --- |
| Overview and active attempt | Stable generation, candidate, scope, stage, approvals, held operations and recovery readiness |
| Graph and projects | Dependencies, exact invalidation reasons, blockers and effective project policies |
| Commits and CI | Source and integrated SHAs, PRs, checks, attempts, outcomes and proof links |
| Build, tests and packages | Expected and observed artifacts, digests, dependencies and missing evidence |
| Releases and adoption | Visibility, previous versions, current snapshot, claimed and observed consumer state |
| Recovery and history | Durable intent, impact preview, actions already applied, unresolved effects, verification and prior attempts |

Provide Refresh, Retry failed CI, Resume, Abort, Rollback and View history. Explain disabled controls and recheck policy, identity and generation at dispatch. Keep inspection read-only. Present the exact affected scope before recovery. Validate the blocked UI independently from the provider. Include a scenario showing a failed Inspector check with three green projects, no release and the previous generation still verified.

## 12. Implementation sequence and gates

| Phase | Deliverable | Required exit evidence |
| --- | --- | --- |
| 01 | Audit coordinator, policy, native contracts and permissions | Reuse decisions, gap list, effect inventory and rollback boundaries |
| 02 | Isolate VAW, Pixie, test identities and destinations | Negative containment probes pass and production reference captured |
| 03 | Reproduce the stable Pixie set | Four projects and SDK consumer function against verified lab artifacts |
| 04 | Define both modes, schemas, approvals and migration | Malformed, incomplete and unsafe policies rejected |
| 05 | Build journal, ownership and restart protocol | Durable progress, stale-worker refusal and deterministic reconciliation |
| 06 | Implement graph and invalidation | Correct order, cycle detection and affected-consumer coverage |
| 07 | Implement Git provider and hosting simulator | Reproducible remote effects, lost acknowledgments and independent truth |
| 08 | Exercise standalone route | Complete successful release and recovery on independent fixture |
| 09 | Exercise workspace route | Complete four-repository delivery with consistent package identity |
| 10 | Integrate baseline and propagation | Whole-set adoption and actual consumer verification |
| 11 | Implement recovery procedures | Prior set restored, or explicit safe hold on unsupported effects |
| 12 | Run injection campaigns | All 70 base cases accounted for with repeatability and regression evidence |
| 13 | Implement and verify administration controls | Correct previews, permissions, status, evidence and safe restart |
| 14 | Rehearse end to end | Repeated interruption, mixed-version rejection and recovery under real lab load |
| 15 | Verify independently | Compare journal against external observations and document discrepancies |
| 16 | Prepare qualified revision and decision record | Candidate identity, coverage, limits, resource use, residual risks and integration verdict |

### Integration into local main

The intended destination after qualification is local `main`. It is also the owner's active VAW runtime. Treat integration as a separate risk even while deployment is frozen.

- Recheck the actual target head, pending work and required repository review process. Build the proposed integration result in the lab against that head. Record the complete candidate tree, policy, template and package identities. A changed merge result invalidates affected proofs. Never silently promote the earlier result.
- Rehearse the transition from a copy of the existing installation, including mixed runtime and adapter versions, old selectors, registered profiles, recovery from an interrupted upgrade and return to the prior supported VAW code. No legacy package selecting the retired capability is admissible.
- Verify the previous and new installations can still resolve the intended profiles, report status, show the catalog, read the baseline and protect their holds without recreating critical state under `.local`. Test the existing installed scopes, agent adapters and administrative surfaces that the change can affect. Keep Bridge checks offline with test identities.
- Test a fresh installation, an upgrade and a restart. Demonstrate that neither the old nor the new entry points can mutate live products through an alternate command, direct project route or missing marker. Never grant live-provider privileges by installing the new code.
- Confirm the exact revision is reviewed, the return path is usable, no unrelated change is included and the current owner instructions permit integration. Apply only the qualified scope. Verify the active runtime again. Keep production registrations and selected packages unchanged unless a separately authorized transition covers them.
- If any gate fails, keep the candidate off `main` and fix it in isolation. A local merge, an installed adapter update, remote publication of VAW and authorization to deploy products are distinct events. Report each separately.

### Future release decision

A successful lab campaign can support integrating the held implementation. It cannot establish that a live external provider behaves exactly like the simulator. Before recommending real product deployment, qualify the external contract against separately authorized test destinations, assess irreversible operations and obtain explicit owner release of the hold for the validated scope. An unresolved provider limitation must stay visible even after successful local integration.

## 13. Evidence and completion criteria

~~~text
Evidence/
  PROGRESS.md
  qualification-summary.md
  environment.json
  production-before.json
  production-after.json
  isolation-report.json
  topology.json
  deployment-history/
  generation-manifests/
  fault-injection/
  rollback-verification/
  compatibility/
  performance/
  administration/
  main-integration/
  final-verdict.md
~~~

Record the exact revision, scope and authorization, fixture source identities, recipe hashes, decisions, fault seeds, commands, artifacts, observed failures, corrections and reruns. Include resource costs, known limitations, simulator versus external coverage, remaining approval boundaries and whether each gate passed. Keep private evidence out of Git and version the generic repeatable regression suite. Retain the evidence needed for future recovery and remove verified disposable fixtures after use.

- [ ] Standalone and coordinated paths work with their applicable CI, tests, packages and release checks.
- [ ] Real lab copies of the four Pixie projects qualify together. The SDK consumer and effective Editor inputs are verified.
- [ ] All commits, artifacts, attempts, approvals and dependency identities are attributable to the correct generation.
- [ ] No lost work, deleted worktree or branch, overwritten external commit or unexplained change to the original installation.
- [ ] Red CI, partial integration, partial publication, partial propagation, lost responses and interrupted rollback have been rehearsed.
- [ ] A mixed generation is detected before it is admitted. Recovery succeeds or blocks explicitly with accurate diagnostics.
- [ ] The independent verifier confirms actual outcomes. All critical failures are resolved and relevant regressions pass.
- [ ] No active dependency on disposable storage. The scratch-deletion scenario passes.
- [ ] Administration controls and existing capability regressions pass. The owner hold and permanent retirement remain effective.
- [ ] The exact integration result and return path are qualified before local integration. External coverage and live release remain separately reported.

No checklist entry is satisfied by writing this plan. The next authorized implementation action, once the owner starts execution, is phase 01.
