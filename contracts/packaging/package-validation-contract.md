# Adapter packaging and validation contract

Contract ID: `void.package/1`

An adapter package is a materialized selection of versioned native skills,
shared contracts, schemas, runtime modules, and one pinned project profile.
Packaging copies authored artifacts; it does not generate skill prose or depend
on a general template system.

Before any destination is exposed, packaging validates the capability catalog,
profile composition, agent manifest, project-specific adapter registry, skill
entrypoints, contract references, schema versions, destination collisions, and
contained paths. Installation is staged and refuses to overwrite an existing
skill.

The installed package records the exact four-component platform version plus
capability, profile, contract, and skill identities. Generic validation uses
synthetic fixtures. Named product profiles are integration evidence and are not
prerequisites for platform validation.

The package manifest, binder runtime manifest, and packaged version document
must agree on the exact platform version. Installed verification rejects
missing or inconsistent version provenance. Updating a product version must
not mutate these derived package files.

A package installed for a workplace also carries its definition and the other member
profiles, and records the workplace in its manifest. It still pins and materializes
skills for one profile. See `void.workplace-binding/1`.

An explicit `-Replace` installs over an existing package for the same agent and profile.
It replaces only the paths that package's manifest declares and restores them if the
replacement fails. Without it, installation keeps refusing to overwrite.
