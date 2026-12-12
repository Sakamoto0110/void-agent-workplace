# Retired task worktree closure

The owner retired `worktree-closure/1` after separating worktree lifetime,
branch integration, and workspace deployment. The original contract
`void.worktree-closure/1` remains in Git history and archived generations.

Preserve the legacy freeze marker and the historical records. Current
installations reject packages that select the retired capability.

See the [workspace lifecycle plan](../../docs/workspace-lifecycle-plan.md)
for current worktree ownership and read-only branch retirement reports.
See [workspace deployment](../deployment/workspace-deployment.md) for the
independent owner hold and post-deployment review.
