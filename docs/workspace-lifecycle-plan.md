# Workspace lifecycle action plan

This plan applies to VAW development and isolated qualification. Use each
consumer's current binding and owner policy before adopting it there. The
[retirement and owner hold](../AGENTS.md#retired-worktree-closure-and-owner-hold-on-deployment) apply to every
step. Qualify Git behavior with disposable repositories and qualify test
storage with the existing shared store and cleanup commands.

## 1. Separate branch and worktree lifecycles

A branch is a Git reference to a commit. A worktree is one checkout of a
repository. Track the task branch and the checkout independently. Closing a
checkout leaves the branch for a separate decision. Integration leaves any
existing task checkout available until its owner closes it.

In an isolated repository, integrate a topic and verify that its worktree
remains registered. Remove the clean test worktree and compare the local and
remote topic references before and after. Both references must keep their
original commit.

## 2. Admit additional worktrees

Start from the existing checkout on the task branch. An additional worktree
requires concurrent work that needs isolation, pending work that prevents a
safe branch switch, or validation that depends on Git checkout behavior. Use
an attempt folder for a quick build, retry, or test. Reuse an existing task
worktree through its validation rounds.

Before creation, record the task, repository, branch or commit, path, reason,
responsible party, and exit condition. Use the [worktree release contract](../contracts/worktrees/worktree-release.md)
to register an assigned checkout before work begins. Register each use before
access. The coordinator accepts the committed handoff after the last use ends.
The assigned worker confirms idle again before releasing the checkout. Qualify
both paths with a quick test and retry that keep the worktree list stable, and a
recorded parallel-work case with an independent checkout.

## 3. Protect integration branches and report retirement

Reserve the project's integration branch, normally `main`, for synchronization
and reviewed merges. Create the topic before editing and use a prefix with a
meaningful subject, such as `feat/export-selection`, `fix/sdk-lookup`, or
`docs/workspace-policy`. Supported prefixes are `feat/`, `fix/`, `docs/`,
`refactor/`, `test/`, and `chore/`. Preserve existing changes when moving
work onto its topic branch.

Commit on the topic, open a PR, complete the required checks, and merge the
reviewed revision. Use the branch retirement report as a separate follow-up.
Run it from the source checkout in PowerShell 7 with reviewed integration
evidence. Verify that the integrated topic SHA and merge SHA belong to the same
merged PR before supplying them. The report verifies ancestry and topic tips
using those declared IDs. This covers squash merges, where the topic SHA can
differ from the integrated commit. The report holds both refs while the topic
is checked out in a local worktree. If Git cannot verify ancestry with the
objects available locally, the report records the check as unavailable and
holds the refs.

```powershell
./scripts/branch-retirement-report.ps1 -RepositoryPath $repo -Branch $topic `
    -BaseBranch main -Remote origin -IntegratedHead $reviewedHead -MergeCommit $mergeCommit
```

Treat the report as an observation. Branch retirement remains a separate owner
decision. Qualify integrated, checked-out, advanced, and unmerged cases.

For a recorded workspace deployment, use
[`deploy cleanup-plan`](../contracts/deployment/workspace-deployment.md#post-deployment-review).
It holds incomplete batches and reports each delivery branch and its worktrees
under that member's workspace policy.

## 4. Share inputs and isolate test outputs

Use [validation workspaces](../contracts/validation-workspace/shared-input-contract.md)
to seal third-party sources, tools, SDKs, and reference fixtures once by exact
content. Place the shared store and linked attempts on the same local volume.
Give each attempt a separate writable output directory under a common test
root. Use a private copy of any shared input that the test must change and
record the exception in its evidence.

Qualify one initial test, an unchanged retry, and two parallel variants.
Verify that the four runs use the same content identity, the shared bytes keep
their hash, and each run owns its output. Check the worktree list before and
after the quick test and retry.

## 5. Retain fixture evidence and bound artifact growth

Apply the [fixture artifact retention plan](workspace-cleanup.md#artifact-retention-plan-for-test-fixtures)
using `build-artifacts/1`. Pilot an atomic fixture with a durable seed,
report and necessary logs, and a named fixture with two iterations and a
live consumer. Register the recipe before each build. Check that release
requires completed validation, separate evidence, verified delivery when
applicable and the end of all registered uses. Keep the latest useful build
of the named fixture and the evidence needed to compare rounds.

Inventory consumer roots at their current location and review retained VAW
directories separately. Protect active SDKs, baseline records, backups, and
unique evidence. Keep the pilot and live inventory in report mode. Once
the owner grants an exact dedicated root, the producer may explicitly
finish one qualifying output registered under that grant. Review historical
folders individually. No sweep or age threshold removes them.
