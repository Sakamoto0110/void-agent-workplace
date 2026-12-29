# Installation maintenance

Code and documentation must be written in English.

## User-owned instances

Follow the [local instance rule](docs/architecture.md#user-owned-instances).
Ship only the definitions and scripts needed to create or migrate instances.
Never commit, push or package an instance or its data, even for tests or a
private remote. Before publication, check outgoing changes and package contents
for generated state and real installation details, including examples and logs.

## Explicit owner authorizations

For project work, consult `AUTHORIZATIONS.md` in the selected consumer governance
root when present. It records bounded owner-approved exceptions and one-time
decisions; project-specific destinations belong there, not in generic runtime
code. Honor a matching explicit authorization without asking for it again.
Preserve its scope, exclusions and revocation conditions. A record is not a
substitute for actual owner approval or proof of native filesystem enforcement.
Do not turn a settings exception into permission for builds, source copies,
unrelated configuration changes or push/publication.

## Retired worktree closure and owner hold on deployment

`.local/` is disposable. Reserve it for regenerable artifacts and throwaway
tests. Keep all durable policy, identity, evidence and recovery state outside it.
Never register or resolve a capability freeze from that directory.

`worktree-closure/1` is permanently retired. Every agent, adapter, and session
must preserve `policies/frozen-capabilities/worktree-closure`, the original
retirement ledger and the access controls on protected files.
Never invoke the retired capability or select a package that declares it,
including through an installation rollback. Keep archived packages and records
as recovery evidence.

The legacy `deploy` route remains frozen. Preserve its original marker at
`policies/frozen-capabilities/workspace-deployment` and keep its inspection
and cleanup reports available.

Only the VAW owner may release the global hold on `deployment/1` after
qualification. Read `vaw.ps1 deployment status` at the selected source runtime.
The private decision in `policies/deployment/owner-release` applies only to
that runtime. A new hold at `policies/frozen-capabilities/deployment` takes
precedence. Preserve these decisions across sessions. Never import a release
into another runtime or infer one from a missing file. An owner release grants
no authority to deploy a product. Require separate installation approval for
the exact operation as specified in the [deployment contract](contracts/deployment/deployment.md).

The owner had treated Git worktrees and branches as interchangeable. That
misunderstanding led to the development of a capability with the potential to
cause severe harm by deleting branches.

## Branches, worktrees, and validation output

Use the [workspace lifecycle plan](docs/workspace-lifecycle-plan.md). Start
task edits on a named topic branch and reserve the default integration branch
for synchronization and reviewed merges. Reuse the task checkout. When an
additional worktree is necessary, record its purpose, owner, and exit condition
before creating it. A checkout ending and a branch becoming eligible for
retirement are separate events. Keep branch retirement in report mode.

Use `vaw.ps1 worktree-release` for assigned checkouts. The assigned worker releases
the checkout only after the coordinator accepts its exact committed handoff and
all uses have ended. Follow the [worktree release contract](contracts/worktrees/worktree-release.md).

## Installation-maintenance scope

For the installation-maintenance scope under operations/tracking/installation-maintenance,
start with PowerShell 7 and `./operations/maintenance.ps1 -Action resolve -Agent codex`.
Discover instructions using `-Action show -Name void-documentation` and verify edits
using `-Action check-docs`. Use `-Agent claude` for that adapter. Read the profile's
documentationTrackingGuide and declared native contracts for the requested work.
The entrypoint supplies the dedicated private binding; do not use a Pixie profile
or register this remote in the default machine registry. Historical old/new
checkouts share that remote identity. Product work keeps its existing owners.

Preserve previous records and campaign freezes. A native binding or successful
structural check does not authorize product implementation, resume or publication.

## Installation transitions

When `installations/installation.json` or the legacy `.local/installation.json`
exists, run `./operations/installation.ps1` with PowerShell 7 before installation
work. It reports the selected root and revisions. Stop if the selectors conflict.
A retained copy or paused transition is an expected state, not a reason to repair
bindings. Read [the transition guide](docs/agent-transition.md), preserve pending
work and reconcile the active instructions. Never rewrite checkpoint pins, run an
automatic force bind or resume a campaign to make an old context appear current.
Product work resolves its own project profile through the selected workplace.
