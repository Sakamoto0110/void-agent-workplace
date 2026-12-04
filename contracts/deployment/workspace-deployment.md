# Workspace deployment

Contract ID `void.workspace-deployment/1`. A selected workplace policy owns
admission and the combined release. It identifies one primary member by profile
ID and lists all members in dependency order. Add a `workspaceDeployment` role
to the workplace definition's governance authority and select
`workspace-deployment/1`, `worktree-closure/1`, `baseline-management/1`, and
`baseline-propagation/1` in each member profile. Each member's worktree policy
must mark `workspaceDeployment: true`. An enrolled implementation task uses the
workspace route for delivery, merge and release. Test worktree actions and
standalone worktree policies keep their existing behavior.

Start or resume from the primary bound repository. Run the installed
`project-binding/vaw.ps1 deploy run -ActivationPath <selection> -RequestPath
<request>` or `deploy status -ActivationPath <selection> -DeploymentId <id>`.
The request names every member and its exact branch and commit. Topic entries
name an existing task worktree and may supply the commit message for reviewed
staged changes. Unchanged entries name the observed remote base. Other bound
members receive `no_op` before the coordinator writes anything. An incomplete
run exits nonzero and reports the phase, confirmed project results, and any
pending checks or failure. Resume with the identical request.
Use `-WaitSeconds` for a bounded wait while checks are pending. Use
`deploy requalify` with the original request to refresh candidate evidence against
advanced bases before cutover. `deploy cancel` releases the deployment slot
before delivery intent while preserving its worktrees and evidence.

The workspace-wide lease serializes deploy effects. Task and repository leases
protect local Git actions. The coordinator observes all PRs before attempting
any merge and checks the exact current head and observed base before each
merge. The provider controls review and merge admission. Independent remote
repositories do not provide one atomic merge. The final integrated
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
Task checkout cleanup is conditional on confirmed integration, synchronization,
reachability and existing worktree preservation rules. Remote topics are kept by
default. A workspace owner decision may be selected explicitly through
`remoteTopicDeletionApproval`. The hash-pinned decision identifies the
contract, workplace ID, exact allowed profile IDs, owner reference, and
`delete-owned-remote-topics` operation. The runtime compares the remote ref
against the delivered head and uses that exact value as its deletion lease.
