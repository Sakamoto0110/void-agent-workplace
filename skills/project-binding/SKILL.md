---
name: project-binding
description: Resolve or establish an explicit local binding between the current Git repository remote and an external project profile. Use when agent tooling must discover project-specific rules without storing agent infrastructure in the project repository.
---

# Bind an external project profile

Use the deterministic resolver before loading project-specific procedures:

```powershell
scripts/resolve-project-binding.ps1 -RepositoryPath <repository-root>
```

Interpret its status without broadening authority:

- `bound`: load only the returned pinned profile and its routed procedures.
- `remote_required`: tell the user that the repository has no configured Git
  remote and ask for a remote name and address. Do not assume GitHub and do not
  add a remote without explicit authorization.
- `binding_required`: show the available remote names and normalized identities,
  then ask which installed profile and revision should be bound. Create the
  machine-local binding only after confirmation.
- `binding_ambiguous`: stop and ask which existing binding should remain.
- `profile_revision_mismatch` or `profile_remote_mismatch`: stop. Do not adopt a
  different revision or profile silently.
- `error`: report the exact local configuration or Git failure.

Register an approved binding with
`scripts/register-project-binding.ps1`. Registration changes only the local
binding registry. It never changes the target repository or contacts the
remote.

A resolved profile supplies routing and procedures, not authorization. Continue
to respect the target project's source of truth, dirty work, mutation gates,
and commit, push, publication, and external-action boundaries.
