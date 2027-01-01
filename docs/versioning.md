# Product versioning

## Canonical form

Void-managed products use `MAJOR.MINOR.PATCH.REVISION` internally. All four
components are non-negative integers without leading zeroes. VAW begins at
`0.1.0.0` because no earlier canonical version or Git tag exists.

The ordinary public projection omits the last component. For example,
`1.4.2.7` is displayed publicly as `1.4.2`. This projection is not a distinct
stored version and cannot identify a particular internal revision by itself.

## Classification

- Increment `MAJOR` for a broken contract, API, or compatibility boundary.
- Increment `MINOR` for a compatible capability or behavior.
- Increment `PATCH` for a functional correction without a compatibility break.
- Increment `REVISION` only when external behavior is unchanged: documentation,
  agent infrastructure, indexes, metadata, housekeeping, or an internal
  refactor without external semantic change.

A mixed change set takes its highest-impact classification. A functional change
cannot be hidden inside `REVISION` merely because the same change set includes
infrastructure or documentation.

Before `1.0.0.0` a product is in initial development: a break increments
`MINOR` instead (`void.versioning/2`). Reaching `1.0.0.0` is an explicit
decision to promise compatibility, not a side effect of the first break.

Increment behavior is deterministic:

```text
1.2.3.4 --major----> 2.0.0.0
1.2.3.4 --minor----> 1.3.0.0
1.2.3.4 --patch----> 1.2.4.0
1.2.3.4 --revision-> 1.2.3.5
```

## The 1.x compatibility promise

Starting at `1.0.0.0`, VAW commits to compatibility throughout 1.x for
documented stable contracts, public APIs and commands, and persistent
formats. The promise covers documented parameters, defaults, machine
readable results, exit codes and the meaning of existing data and controls.
A minor release may add optional features. A patch may correct behavior
within a contract. A revision may only change internal details. Removing a
supported operation, changing its documented meaning, or invalidating a
supported persistent format without a compatible migration requires a new
major version.

A newer 1.x reader must preserve supported 1.x data or provide a documented,
recoverable conversion. A conversion must verify its inputs, retain the
last working selection, and reject incompatible writes. A previous reader
need not understand new features. A downgrade requires its own verified
return procedure. Keep the original installation and a current backup.

The data laboratory and the execution controller are experimental. Their
interfaces are outside this commitment. Internal implementation details,
generated caches and exact human-readable layout are also outside it.
The documented boundaries for permissions, suspended operations and
retired capabilities still apply. Compatibility never authorizes a write,
a deployment or a change to an installed package.

The [RC2 checkpoint](release-candidate-2.md) predates this promise.
Its `0.17.0.0` installations retain their exact version and package identities.

## Local commands

Read the canonical and public forms:

```powershell
pwsh ./scripts/get-version.ps1
```

Preview a classified increment, then repeat without `-WhatIf` only when the
version-file update is authorized:

```powershell
pwsh ./scripts/update-version.ps1 `
    -VersionPath ./version.json `
    -Component revision `
    -ExpectedVersion 0.7.0.0 `
    -WhatIf
```

The update command always requires an explicit product version-file path.
When invoking an installed script, pass the canonical version file of the
intended product outside the adapter package. The installed runtime's own
version is immutable provenance and is rejected as an update target. Its
version document and both package manifests must remain consistent.

## Independent version axes

The product version does not replace or implicitly modify:

- JSON Schema `schemaVersion`;
- shared contract versions;
- capability versions;
- project profile revisions; or
- state-machine versions.

Those identifiers describe compatibility of their own contracts. The product
version identifies a complete product state.

## Provenance and authority

Multi-agent records and installed package manifests retain the exact internal
product version. Public documentation, a release title, or another human-facing
surface may use the three-component projection.

Updating a version file requires an explicit path and exact expected current
version and uses an atomic write. It does not authorize a commit, tag, push,
package, publication, deployment, or release.
