# Adapter packaging and validation contract

Contract ID: `void.package/1`

An adapter package is a materialized selection of versioned native skills,
shared contracts, schemas, runtime modules, and one pinned project profile.
Packaging copies authored skills and contracts. It also emits installation-specific
location records for the agent entrypoints.

Before any destination is exposed, packaging validates the capability catalog,
profile composition, agent manifest, project-specific adapter registry, skill
entrypoints, contract references, schema versions, destination collisions, and
contained paths. Installation is staged and refuses to overwrite an existing
skill.

The installed package records the exact four-component platform version plus
capability, profile, contract, and skill identities. Generic validation uses
synthetic fixtures. Named product profiles are integration evidence and are not
prerequisites for platform validation.

Every installation writes the absolute VAW source and installed command roots
to `project-binding/runtime.json`. The companion `project-binding/activation.md`
records those paths and the absolute command and resolver entrypoints for agents.
The installed `project-binding` skill names the absolute command root and
activation contract path directly.
Project and workplace activation also record the absolute registry used to bind
the project. Install at the final destination and regenerate these records on a
later activation after a move or registry change. Machine-local paths belong in
these generated records and any project-facing activation instructions the caller
writes. Keep shared, authored contracts portable.

The package manifest, binder runtime manifest, and packaged version document
must agree on the exact platform version. Installed verification rejects
missing or inconsistent version provenance. Updating a product version must
not mutate these derived package files.

A package installed for a workplace also carries its definition and the other member
profiles, and records the workplace in its manifest. It still pins and materializes
skills for one profile. See `void.workplace-binding/2`.

Standalone activation can select available capabilities from the pinned
profile. The installed runtime records this selection as `capabilityIds`,
while keeping the authored profile composition. The installed catalog checks
the package manifest against the selected capabilities and materialized skills.
Packages without a capability selection use the full profile composition.

For standalone projects, `Activate.ps1 -ExcludedSkill` accepts adapter-qualified
names such as `codex/void-versioning`. A platform skill exclusion removes its
covered capabilities for that adapter, including dependent capabilities.
The project binder remains required. Project-specific exclusions are pinned
in the installed runtime as `excludeProjectSkills`. The project receipt keeps
the requested exclusions and each adapter's effective capability IDs. Check
and reuse compare each package with its own selection. Receipts that predate
per-adapter selection continue to use the shared capability list.

An explicit `-Replace` installs over an existing package for the same agent and profile.
It replaces only the paths that package's manifest declares and restores them if the
replacement fails. Without it, installation keeps refusing to overwrite.
