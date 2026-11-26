# Plan: explicit workspace write authority

Status: proposed implementation plan; documentation only. Owner: generic VAW platform, with project-owned workspace declarations and native host integration. Requested on 15 November 2026 after raw-input locations were reused for builds and source copies. This document grants no write exception and installs no enforcement.

## Intended rule

An external path supplied as input grants only the read access needed for the authorized task. It cannot become a workspace, output root, cache, build directory, source snapshot, clone/worktree destination, export staging area, log or backup destination by inference. Build artifacts and code copies belong inside explicitly admitted physical workspace roots. Renaming such an output, wrapping it in an archive or calling it a review/backup does not change its class.

Other eligible writes outside those roots require an explicit human approval for the concrete operation and exact destination. An ordinary external-write grant cannot authorize builds or code copies. If the owner later wants a different physical workspace, that requires a separate, explicit workspace-admission decision, with the changed boundary shown before any creation. A worker cannot reclassify an external input or admit its parent as a workaround.

This preserves the distinction between knowing a path, being technically able to access it, and being authorized to write there.

### Explicit application-settings exceptions

A consumer may record a standing owner-approved exception in its governance `AUTHORIZATIONS.md` for an application's normal settings persistence. The record must identify the application, actual user-specific directory, allowed configuration files and required save helpers, purpose, duration/revocation and exclusions. Keep concrete application names and paths consumer-owned; the generic runtime must not hard-code them. Reuse a matching explicit approval across its stated scope instead of asking the owner on every launch.

Such an exception permits only the approved settings effects during an otherwise authorized task. It does not admit the settings directory as a workspace/output root or authorize builds, SDK payloads, project content, code copies, reports or arbitrary caches. Environment overrides, parent directories and filesystem aliases cannot broaden its resolved destination. Changes outside the approved scope require separate authority. Build/temp caches still belong in admitted output roots.

These records document owner decisions; they do not install enforcement or make an agent-authored file a trusted grant. The planned native admission mechanism must bind the original owner approval to the declared effects and reject attempts to use a settings exception for another purpose.

## Topology and current gap

| Owner/surface | Current fact | Planned responsibility |
| --- | --- | --- |
| Workplace/profile owner | Membership identifies independent projects; remote identity does not identify a particular checkout directory. | Declare exact physical source, governance and scratch/output roots. Never infer the shared ancestor as writable. |
| Baseline runtime | Workspace registrations have absolute `root` and `outputRoots`; checks reject several ownership/SDK/store overlaps. They do not establish a human-authorized workspace perimeter. | Refuse registration, preparation, propagation and invocation outside the admitted boundary; registration is subordinate to authority. |
| Execution controller | Trusted handlers and effects are governed at its protocol boundary; direct alternate tools are explicitly outside containment. | Use the same boundary evaluator before any effect, including output/log/state setup. |
| Native agent host/driver | Connecting the VAW MCP endpoint does not disable shell, patch, filesystem or other tools. | Enforce allowed effects for the complete session and child-process tree; authenticate human grants. |
| Project integrations | Interpret SDKs, build systems and effective inputs. | Declare actual build/export/cache locations, preserve source ownership, and verify effective settings without granting themselves destinations. |

Relevant current code/contracts: `src/VoidAgent.Baseline/VoidAgent.Baseline.psm1` (`Get-BaselinePath`, `Assert-BaselineWorkspaceLocations`, `Register-VoidAgentBaselineWorkspace`); `schemas/baseline/workspace.schema.json`; `src/VoidAgent.Controller/VoidAgent.Controller.psm1`; [controller trust boundary](../contracts/execution/controller-contract.md); [baseline contract](../contracts/baseline/baseline-contract.md). Reuse their path/ownership/lease work where it actually satisfies the new rule; do not assume existing separation checks prove authorization.

## Small implementation boundary

Add one shared, versioned write-authority contract/evaluator and wire it into existing registration, dispatch and native adapters. Do not create a second baseline store, a campaign/workflow engine or a watcher service. The native host must expose a trusted approval/permission mechanism; a Markdown instruction or model-authored JSON file is not an equivalent mechanism.

The implementation spike must choose the smallest usable host enforcement mechanism before claiming prevention. Current APIs have not been qualified for this purpose. If a host cannot restrict alternate write tools and child processes, report that limitation and refuse to launch a session advertised as write-contained; do not silently fall back to unrestricted execution.

### Authority and path roles

Use explicit records for the following roles; field/schema names remain an implementation choice:

| Role | Rights and limits |
| --- | --- |
| Workspace source/governance root | A specific admitted physical root and the task's existing write scope. Inclusion does not authorize unrelated edits. |
| Workspace output root | A specific owned descendant reserved for build, test, export staging, reports, logs and backup outputs. It cannot contain another source owner. Prefer an existing workspace-local `.local` area. |
| External input | Read-only selection of necessary files/directories. No sidecars, extraction, thumbnail caches, generated files or source writes beside the input. |
| Eligible external effect | Exact approved non-build/non-code output and operation, with explicit duration/use limits, including an owner-approved standing settings exception until revocation. No parent-directory wildcard grant. |
| Host-owned operational storage | Declared session infrastructure such as the tool host's own transcript, outside model-controlled outputs. Not available as an arbitrary shell/build destination. Any storage created on the user's behalf still needs its proper authority. |

Each checkout/worktree has its own admitted path even when its remote/profile matches another. Worktree creation must also declare its Git administrative writes to the authorized common repository. A source snapshot is labeled with its origin, content hash and purpose; it is not registered as a worktree merely because it contains source files.

Installed SDKs, package stores and licensed assets outside the workspace are read-only inputs for ordinary builds. Existing external caches do not become writable because a tool normally uses them. Redirect build/user-config/temp/restore caches into admitted output roots when supported and qualify the actual tool behavior. If an operation cannot work within the rule, stop it. Do not silently add AppData, the user profile, `dev`, a drive root or a common ancestor to the allowlist. Future installation/delivery operations need separately reviewed authority; they must not relabel ordinary builds/code copies to bypass this policy.

### Approval semantics

1. Before requesting an external effect, prepare a reviewable description of the operation, canonical destination, affected existing files, create/overwrite behavior, reason and duration. Preparation may happen in the admitted workspace; it must not pre-create the external destination.
2. The human must explicitly approve that concrete effect through a trusted host channel. Ambiguous path mentions, previous unrelated approvals, silence, task names, model confidence and a child chat's instruction text are not grants.
3. Bind the resulting authorization to the current workspace/policy revision, task/session, operation, exact canonical path or tightly bounded subtree, allowed effects and use/expiry constraints. Record the actual approval reference. Reject expired, revoked, forged or mismatched grants before the write.
4. The authority must be protected from the agent that consumes it. An unrestricted writer can forge its own JSON receipt; checking the format or presence of that file is insufficient. The host must validate issuance and control token use/replay, rather than trust an agent-produced claim that the owner approved.
5. Delegation passes the current bounded roles and any valid grant references, with equal or narrower scope. It cannot turn an input into an output or reuse an installation exception for testing. Policy/root changes invalidate dependent grants and require explicit re-admission.

### Enforcement points

- Resolve the effective policy at session admission. Missing or stale authority blocks governed writes, without blocking permissible read-only diagnosis.
- Run the evaluator before creating a workspace/attempt, Git worktree, output slot, build directory, projection, export staging area or operation log. All side effects count; do not create output first and ask afterward.
- Baseline `register`, `sync`, `invoke` and `propagate`, shared-store materialization and controller handlers use the same decision. Closed schemas must not silently reinterpret old `outputRoots` as a grant. Older runtimes/profiles that cannot enforce the selected contract must refuse its write routes.
- Native tools that can write (shell, patch, filesystem, IDE/UI automation or other connectors) must be restricted or mediated consistently. A policy checked only by VAW cannot stop a direct `exec` call. Approval UI alone is insufficient if another tool retains unrestricted writes.
- Restrict the whole child-process tree. Environment variables/output flags reduce accidental cache writes but are not a sandbox. A compiler, restore hook, custom build step, generated script or GUI application's implicit save must not bypass the boundary.
- Capture attempted/admitted effects and actual results. Unknown destinations or unqualified handler behavior fail before execution. Unexpected effects are failures requiring preserved evidence, not a successful run justified by a later report.

### Windows path and filesystem cases

Compare final filesystem identity and containment, not string prefixes. Normalize case/separators and reject ambiguous relative/drive-relative, traversal, device/ADS, unsupported network/alias and trailing-dot/space forms. `workspace-other` is not a descendant of `workspace`.

Resolve existing parents before creating a missing descendant, inspect reparse points/junctions/symlinks, and prevent a resolution-to-write race. Include rename/move destinations and copy sources as distinct effects. Hard-linked files can expose an external object through an internal name: use the existing immutable-store/copy-on-write pattern only after verifying its isolation, or refuse such writes. A preflight path scan alone cannot prove these properties; native enforcement and adversarial tests are required.

## Execution slices and acceptance

| Slice | Concrete deliverable | Exit evidence |
| --- | --- | --- |
| 1. Authority and host feasibility | Define the single contract, owner-approved root model and trusted grant source. Prototype host restrictions in a disposable workspace. | Direct shell/patch and child-process attempts to write an external sentinel are denied; input reads remain usable. Report supported hosts/platforms and unavailable protections. |
| 2. Common evaluator | Canonical path/role/grant decision with no side effects on refusal; integrate registration and baseline dispatch. | Focused tests cover outside roots, spoofed grants, input-to-output promotion and filesystem escapes. Existing baseline identities remain unchanged. |
| 3. Native route coverage | Apply the same authority to agent tools, controller handlers and children; qualify ordinary build/cache behavior inside allowed roots. | A real disposable compile/test run succeeds inside the workspace; adversarial hooks cannot create or modify external sentinels. Shell permissions cannot be widened by the model. |
| 4. Workspace adoption | Review explicit Pixie member/governance/scratch paths, install compatible packages and handoff rules through the existing versioned process. | Both Codex and Claude adapters report the same boundary and limitations; a delegated worker receives inputs as read-only and cannot widen destinations. |
| 5. Retained artifact disposition | Inventory old external runs and references without mutation; propose any relocation separately. | No move, deletion, reference rewrite, automatic import or authorization grandfathering. Owner decides any later migration. |

Slices are not evidence that enforcement already exists. Route-level admission and complete-session containment are separate gates; the latter is required before claiming VAW prevents the observed shell bypass. A compatibility fallback may offer read-only inspection, not an unguarded write route. No watcher/heartbeat is necessary for the write decision.

Minimum focused acceptance cases:

1. An owner supplies an external raw-assets directory: reads/import into an internal disposable project succeed; writes/sidecars beside the raws are denied.
2. Attempt the observed `New-Item dev/PixieAssetTests/...`, MCP `--artifacts-path`, source-copy and review-executable patterns using a disposable outside sentinel, never the real retained directory: deny before creating anything.
3. A general external-write grant still cannot authorize build/code-copy output, including renamed/archive/export/backup forms. A legitimate explicitly approved eligible effect is bounded to its destination and cannot be replayed after expiry/revocation.
4. Existing directory, `PXW` name, same Git remote, a read grant, prior installation approval and delegated prose all fail to widen authority.
5. Absolute/relative traversal, prefix collisions, junction/symlink races, hard links, ADS/alternate path forms and rename destinations cannot escape; unsupported cases refuse explicitly.
6. A build step spawns a process that ignores requested output flags or writes to default user caches: the external write is prevented, and the job is not reported successful.
7. Changing/reloading a baseline, launching a second worktree or resuming a task does not inherit a grant for a different path/session/policy. Receipt/source identity changes do not erase existing audit evidence.
8. A host with an unrestricted alternate write channel refuses the contained-write session. A passing VAW-only test cannot satisfy this gate.
9. An explicitly approved application-settings exception permits only its listed settings and narrowly defined atomic-save helpers. Normal launches within that standing scope need no repeated approval; build/code-copy output in the same directory, parent-directory writes and revoked or widened effects remain denied.

## Evidence, compatibility and current non-actions

Record policy/root revisions, approval references, normalized and resolved paths, operation/handler identity, applicable grant, denial reason, child-process enforcement and observed output identity. A local receipt is evidence only within its verified authority/host boundary. Never label a non-Git source copy as a worktree or a copied review executable as the canonical installation.

Keep existing source and installed contract meanings intact until a reviewed versioned adoption. Exact schema/version changes, host integration API and the minimal OS mechanism are unresolved engineering choices for slice 1, not assumptions that the current environment can enforce them. No full-session prevention claim is accepted while any alternate effect path remains unrestricted.

This planning change updates no code, policy JSON, registration, grant store, SDK selection, host permissions or installation. It moves/deletes nothing and does not resume frozen campaigns. The concrete Pixie incident and evidence remain workplace-owned at `projects/.governance/incidents/2026-11-15-integrity/EXTERNAL-WRITE-DEVIATION.md`; the platform plan remains project-independent.
