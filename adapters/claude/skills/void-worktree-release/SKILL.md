---
name: void-worktree-release
description: Release an assigned local worktree after an accepted commit handoff and confirmation that its users have left.
---

# Release an assigned worktree

Read `void.worktree-release/1` for the owner-provisioned authority, participant
credentials, use leases, handoff and acceptance. Use
`../project-binding/vaw.ps1 worktree-release` with the primary repository path.
Register use before accessing a managed checkout. The coordinator assigns the
checkout and accepts the exact handoff. The assigned worker confirms idle and
releases the checkout. Preserve the coordinator's topic branch.
