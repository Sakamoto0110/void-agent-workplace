# Four-component versioning contract

Contract ID: `void.versioning/2`

The canonical internal product version is
`MAJOR.MINOR.PATCH.REVISION`. All four non-negative numeric components are
required in versioned records and internal provenance.

- `MAJOR` changes when a contract, API, or compatibility boundary breaks.
- `MINOR` changes when a compatible capability or behavior is added.
- `PATCH` changes for a functional correction that preserves compatibility.
- `REVISION` changes only when external behavior is unchanged, including
  documentation, agent infrastructure, indexes, metadata, housekeeping, and
  internal refactors without external semantic change.

A change set is classified by its highest-impact change. Incrementing `MAJOR`
resets the other components to zero; `MINOR` resets `PATCH` and `REVISION`;
`PATCH` resets `REVISION`; and `REVISION` increments only itself.

While `MAJOR` is `0`, the product is in initial development and has made no
compatibility promise: a broken contract, API, or compatibility boundary
increments `MINOR` instead of `MAJOR`, and `1.0.0.0` is reached only by an
explicit decision to promise compatibility. From `1.0.0.0` on, the rules above
apply without exception. The classification is unchanged; only the component
that a break increments differs before `1.0.0.0`.

The usual public projection is `MAJOR.MINOR.PATCH`. Omitting `REVISION` from a
display or public release name never removes it from internal provenance,
package manifests, or coordination records. Multiple internal revisions may
therefore share one public projection.

Version updates require an explicit canonical product version-file path and
the exact expected current version. Installed adapter packages retain immutable
version provenance: their runtime and manifests describe the packaged platform,
not a writable product version. A package version file is never a bump target.

Product versions are independent from schema versions, contract versions,
capability versions, profile revisions, and state-machine versions. A product
version change never updates those axes implicitly and grants no authority to
commit, tag, push, package, publish, or release.

## Changes from `void.versioning/1`

Version 2 adds the initial-development rule: before `1.0.0.0`, a break
increments `MINOR`. Everything else is unchanged.
