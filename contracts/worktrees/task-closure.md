# Task worktree closure

Contract ID: `void.worktree-closure/1`

A project selects `worktree-closure/1` in its profile composition and keeps
`worktree-closure.json` beside the profile. Existing profiles require no change.
For hosted delivery, the project owner supplies the destination, complete list
of expected CI check names and producing GitHub App IDs, and permitted merge
method. For example:

```json
{
  "contractId": "void.worktree-closure/1",
  "delivery": {
    "provider": "github", "remote": "origin", "repository": "example/project",
    "base": "main", "expectedChecks": [{"name": "build", "appId": 15368}],
    "mergeMethod": "squash"
  }
}
```

Use `"delivery": null` for test-only or locally bound projects, an empty check
list for a project without CI, and a null merge method for a project that keeps
green PRs open.
This provider supports same-repository GitHub.com PRs. An expected entry can
identify a check run by name and App ID, or an external commit status as
`{"context":"external/build","creatorId":12345}`. Only the newest status for
that context and SHA can pass. The configured producer must have posted it.
If CI cannot be described faithfully with these identities, keep automatic
merge disabled. The ordinary project, workplace, route, authorization and
review rules apply. Use credentials subject to the repository's protections.
Selection alone grants no permission to commit, publish or merge.

## Trigger and ownership

Only the task that needs a new temporary Git checkout opens a record. Working
in an existing checkout, running another test or discovering the skill has no
closure action. Before creating a validation tree, follow the decision order in
[the shared-input contract](../validation-workspace/shared-input-contract.md).
Record which exception needs independent bytes or Git metadata. Reuse immutable
inputs across attempts. Use the following commands with PowerShell 7 from the
primary repository. In source supply the same external profiles and binding
as discovery. In an installation use the command under `project-binding/scripts`
and omit `ProfilesPath`.

```powershell
$entry = 'path/to/scripts/worktree-closure.ps1'
$task = @{RepositoryPath=$primary; BindingsPath=$bindings; Task='parser-fix'}
& $entry @task -Action create -Kind implementation -Branch 'task/parser-fix' `
    -Path $newTree -Reason 'Deliver the parser fix'
& $entry @task -Action use -UserId 'neko-review'
& $entry @task -Action release-use -UserId 'neko-review'
& $entry @task -Action close -Message 'Fix parser handling of empty input'
& $entry @task -Action follow -WaitSeconds 600
```

Use one stable task ID for retries. Consumers register their own use **before**
access and release it only after their last access. Register a pending handoff
before the producer closes. The creator checks for other editors, processes
and undeclared consumers before invoking closure. Git locks and registered
uses protect local removal. A consumer can keep using a checkout while its
already committed deliverable is published. The contract versions the task record
and policy independently of the platform package. Each task record is serialized with an OS file lock under the
common Git directory and bound to the worktree's private Git directory.
Coordination covers participating users. A process with access to the repository
can work outside this protocol.

## Deliver and release

When publication is deferred, close with `-Disposition retain -Reason <why>`
and a future `-ReviewAt` to record a review point without committing or pushing.
Choose an explicit new disposition when ready to release.

Review and stage only task changes. Close commits that index or uses the task's
already committed HEAD. Unrelated local files remain the owner's responsibility.
A locally bound implementation returns `held` with `local_implementation` and
keeps the commit, branch, and checkout for the project owner. For hosted
delivery, the command pushes the exact commit
to a fresh topic ref at the bound destination after confirming that the remote
base contains the task's starting revision. It finds or creates the same PR,
then verifies its base, branch, repository and HEAD. A failed push or PR
request leaves the worktree and recorded commit available. Retry `close` after
resolving the error. An ambiguous PR, conflicting remote ref, changed authority
or unexpected local HEAD stops the affected operation. Inspect `status` and
reconcile with the project owner when authority or identity has changed.

After verification, ordinary Git worktree removal can proceed immediately.
Untracked and ignored files, uncommitted changes, hidden index flags, private
commits, locks and pending operations hold the checkout for inspection. Move
unique material to its project-owned destination before retrying. The branch
survives removal. Retrying a completed close uses the record without acting on
a new folder that happens to occupy the old path.

For a verified PR with `integration: follow`, run `follow` from the primary
checkout. PR creation normally starts the project's CI. If the project's CI
needs an explicit start, use its authorized trigger. The bounded wait polls only
this PR and its commit, at most once per minute after the initial observation.
Resume on a CI or review event or continue the bounded wait for pending checks.
For `open_no_ci`, finish with the PR open. The runtime creates no scheduler.

A merge requires a nonempty expected set, a completed successful check for
each identity on the current head, an eligible open PR, the configured method
and provider permission. Skipped, neutral, cancelled, failed, missing, stale
and incomplete runs cannot qualify. A later head must still contain the
delivered commit and qualify on its own. The merge request names the exact
checked SHA. Drafts, pending required reviews, merge queues and other branch
restrictions stay with the provider. A provider denial leaves the PR available.
Use a project-approved correction on the topic branch and follow the PR again.

## Retain test evidence in proportion to its value

A test worktree uses detached HEAD and never creates a delivery commit or PR.
Use the task's known outcome, reproduction cost and risk of losing unique
evidence at closure. No model call or general workspace scan is needed per test.

```powershell
$test = @{RepositoryPath=$primary; BindingsPath=$bindings; Task='checkout-probe'}
& $entry @test -Action create -Kind test -Path $newTree -IndependentInput git-or-checkout `
    -Reason 'Exercise Git metadata at the actual checkout path'
& $entry @test -Action close -Disposition summary `
    -Result 'Input sample.txt, command ./probe.ps1 sample.txt, exit 0.'
```

- For a small reproducible test, `summary` keeps the starting revision, reason
  and a compact result. Include the input, command, diagnostic or capture needed
  to understand or reproduce it.
- For approved qualification, promote the required artifact and evidence to a
  durable project location, then pass `-Disposition evidence -EvidencePath <path>`.
  For a failure with a sufficient smaller reproduction, promote that reproduction.
  Put logs, binaries and output outside the checkout when the harness supports it.
  If a run already produced local files, inspect and move the required materials
  and dispose of verified regenerable output under existing project authority.
  A remaining local file holds the worktree. Keep markers belong with the
  promoted evidence so a marker on its parent does not retain the entire run.
- For an expensive or rare failure whose evidence cannot yet be separated,
  use `-Disposition retain -Reason <why> -ReviewAt <timestamp-with-offset>`.
  The record preserves the checkout until a reviewer chooses a new disposition.
  The review time is a decision point and grants no automatic deletion.

Use the project's evidence store when a result must outlive the local repository.
[General workspace cleanup](../cleanup/workspace-cleanup-contract.md) has its own
policy and Git guards. An explicit maintenance request, space pressure, or an
existing schedule can trigger that separate procedure.
