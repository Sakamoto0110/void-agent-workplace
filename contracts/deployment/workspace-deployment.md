# Workspace deployment

This capability is retired from the catalog and both agent adapters.
Use `deploy status` and `deploy cleanup-plan` through project binding to
inspect historical records. The owner decision for [deployment/1](deployment.md)
cannot enable legacy mutations. The following text describes historical
behavior and preserves the meaning of existing receipts.

Contract ID `void.workspace-deployment/1`. A selected workplace policy owns
admission and the combined release. It identifies one primary member by profile
ID and lists all members in dependency order. Add a `workspaceDeployment` role
to the workplace definition's governance authority and select
`workspace-deployment/1`, `baseline-management/1`, and
`baseline-propagation/1` in each member profile. Set each policy member's
`delivery` to its bound GitHub repository, remote, base branch, required CI
checks, and merge method.

Start or resume from the primary bound repository. Run the installed
`project-binding/vaw.ps1 deploy run -ActivationPath <selection> -RequestPath
<request>` or `deploy status -ActivationPath <selection> -DeploymentId <id>`.
Omit `-DeploymentId` from `deploy status` to inspect the workspace's policy and
baseline configuration and independent deployment hold. This observation describes the
installation selection. Deployment validates the policy and exact request at
admission.
Set `sourceMode` to `reconciled-branch`. The request names every member and its
exact branch and commit. The coordinator supplies a reviewed, committed topic
tip after reconciling its contributors. The local topic ref identifies the
source independently of checkout lifetime. Unchanged entries name the observed
remote base. Other bound members receive `no_op` before the coordinator
writes anything. An incomplete run exits nonzero and reports the phase,
confirmed project results, and any
pending checks or failure. Resume with the identical request.
Use `-WaitSeconds` for a bounded wait while checks are pending. Use
`deploy requalify` with the original request to refresh candidate evidence against
advanced bases before cutover. `deploy cancel` releases the deployment slot
before delivery intent while preserving its worktrees and evidence. The
installation holds deployment mutations under the owner policy recorded at
`policies/frozen-capabilities/workspace-deployment`. A missing file cannot release the hold.

The workspace-wide lease serializes deploy effects. A repository lease
protects each local base synchronization. After candidate qualification, the coordinator
publishes only the selected reconciled commit and opens a pull request against
the configured base. It observes all PRs before attempting any merge and
checks the exact current head and observed base before each merge. It requires
confirmation that GitHub's automatic branch deletion is disabled before
delivery and each merge, and checks that the topic still points to the exact
delivery commit after GitHub confirms the merge. The provider controls review
and merge admission. Independent remote repositories do not provide one atomic merge. The final integrated
qualification always rebuilds from the observed integrated source identities.

## Workspace-owned handlers

The selected policy pins two PowerShell scripts by SHA-256 relative to its own
directory. They receive `-Phase`, `-RequestPath` and `-ResultPath` and must
produce a JSON object in the latter. The workspace supplies its own trusted
build, package, test, compatibility and cutover procedures. The runtime treats
the handlers as trusted project code. Their effects remain subject to owner
authority and the selected product and workplace policies.

- Qualification phases are `candidate` and `integrated`. The request gives
  each member's isolated detached source root, exact commit and tree, base,
  topic, dependency IDs, and a unique directory for outputs. Keep those source
  roots clean and use outputs outside them. The handler returns `status:
  passed`, the deployment `id`, the `phase` and exactly one entry in
  `members` per bound profile. Each entry supplies `profileId`, `commit`,
  `tree`, attempt-relative `build`, `test` and `compatibility` evidence
  files, a nonempty `package` list of attempt-relative artifact files, and
  `consumedPackageSha256` for the declared dependencies. The runtime hashes
  files again at each delivery boundary. The integrated result also names an
  attempt-relative `candidatePath` for a baseline candidate declaration using
  the selected location map. The core adds its integration evidence and
  captures the immutable snapshot. Obtain the existing exact owner approval
  before resuming to cutover.
- Cutover phases are `cutover` and `probe`. The request identifies the
  approved snapshot and exact integration receipt. Return the deployment
  `id`, `snapshotId`, and `status` of `deployed` or `not_applied`. A
  deployed result cites an attempt-relative `evidence` file proving the
  selected product cutover. The probe observes the real cutover state after a
  lost reply. If effects cannot be established, fail and retain the pending
  intent. Only a positive `not_applied` observation permits another dispatch.
  A cutover that switches the active VAW installation must also return the
  observed `activationSha256`. The coordinator verifies the new package
  inventories, binding, and stable deployment and baseline authorities before
  promotion.

Cutover and promotion are separate recorded effects. A confirmed cutover invokes
baseline propagation with the exact approved snapshot and the original expected
generation. The baseline coordinator journals activation and resumes the same
target. The deployment reports completion only after verified current adoption.
Worktree and branch retirement belong to the
[workspace lifecycle plan](../../docs/workspace-lifecycle-plan.md). Completing
or replaying a deployment preserves task checkouts and local and remote topic
branches.

## Post-deployment review

From the selected package, use `deploy cleanup-plan -ActivationPath <selection>
-DeploymentId <id>` to inspect the local delivery branches and their registered
worktrees. Each member may set `postDeployment.localBranch` and
`postDeployment.worktrees` to `report` or `retain`. Both default to `report`.
`retain` records the workspace's decision to keep that resource. The report
always records remote delivery branches as retained. Its scope is the delivery
branch recorded for each member. Worker branches and detached worktrees stay
under their own workflow.

The command is read-only and available during the deployment hold.
Incomplete and legacy deployments return a hold. For a completed deployment,
the report verifies the exact merged PR against the current remote base using
locally available Git objects. A local delivery branch is marked `review` only
when its recorded commit is still the local and remote tip, its merge is
verified, and Git shows no checkout of that branch. A worktree marked `clean`
passed Git's tracked and untracked file checks. Git cannot establish whether
an agent, process, or other consumer is using a branch or checkout. `review`
requires that separate confirmation and conveys no authorization to delete.

## Existing deployments

Use `deploy status` to read legacy records. Requests with task worktree fields
and policies with remote-topic deletion approval belong to the legacy flow.
Before starting a reconciled-branch delivery, the operator reconciles any
pending legacy delivery against its recorded provider and baseline effects.
Use a new reviewed policy and request with a new deployment ID.
