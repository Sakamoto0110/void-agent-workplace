---
name: void-workspace-deployment
description: Coordinate a qualified workspace deployment from its designated member and verify adoption of the new baseline.
---

# Deploy a workspace

Read the selected workspace deployment contract and owner policy. Use
`../project-binding/vaw.ps1 deploy run` from the designated project's bound
checkout with the active selection and the reviewed reconciled branch and
commit for each member. Use `deploy status` and the deployment ID to read
progress. Resume with the same request. A no-op, a merged PR, and an active
snapshot are distinct outcomes from a completed deployment. Use
`deploy cleanup-plan` with the active selection and deployment ID for a
read-only review of the delivery branches and their worktrees. Retirement
requires a separate owner decision.
