---
name: project-binding
description: Resolve an explicit local binding and load the exact project profile and capability composition before Codex performs project-specific work.
---

# Resolve project capabilities

Resolve the paths below from this installed skill directory, not the target
repository: `scripts/runtime` contains the bundled VAW runtime, and `..` is the
package root.

Run `scripts/resolve-project-binding.ps1 -RepositoryPath <repository-root>`
using the supplied `-BindingsPath` when provided. Report resolution failures
exactly rather than repairing a binding or adopting a different profile.
Stop on every status other than `bound`; do not create or change a Git remote.

When bound, read the returned `profilePath` and `compositionPath`. Build the
native reading set from both registries:

- Read `scripts/runtime/capabilities/registry.json` and
  `scripts/runtime/adapters/codex/manifest.json`. The former defines capability
  IDs and exact versions; the latter maps them to global Codex skills. Select
  manifest entries only when all their capabilities are selected by the
  composition at those exact versions. Require exactly one selected native
  provider for each selected capability that requires an agent skill.
- Read the returned `adapterRegistryPath` and add its entries with an
  `adapters.codex` implementation. This registry describes project-specific
  additions, not the global skill inventory; it does not replace the manifest.

Read `../void-package.json` to obtain the exact platform version and reconcile
its installed inventory with the combined selection. Read every selected
`../<declaredName>/SKILL.md` completely before project-specific work. This entry
skill need not be reread if its full contents have already been read.

Read each selected entry's `readContracts` in full. Map platform contract IDs
using `contractIds` and `contractPaths` in the capability registry; resolve those
paths from `scripts/runtime`. For profile-owned contracts, use `sharedContracts`
in the profile registry and resolve paths from the directory containing
`profilePath`. Follow the selected skills and contracts to any further
task-required references or schemas.

Stop on missing resources, uncovered capabilities, or an inventory mismatch.
Listing or searching a file is not a complete read. Do not report discovery as
complete while a selected skill or required contract remains unread.

Use source and repository evidence to resolve ambiguity. Preserve the exact
profile revision and reject an unsupported capability version instead of
adopting another version silently. Reconfirm the target repository's declared
authority routes and evidence boundaries before continuing inherited work.
Treat its source and declared authorities as project truth.

Neither binding nor capability discovery grants mutation, commit, push,
publication, or external-service authority. A selected capability is not
necessarily authorized to operate; apply its contract's current restrictions.
