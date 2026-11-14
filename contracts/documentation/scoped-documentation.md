# Scoped documentation checks

The checker validates structure, never product acceptance or runtime binding.
Its default mode retains the single-repository boundary. Cross-scope behavior is
opt-in through `scopeId`, `scopes`, and optionally `identityManifest` and
`identityBaseline`. All configuration paths resolve against `RepositoryPath`.
The [configuration schema](../../schemas/documentation/checkdocs.schema.json)
describes these options. Runtime workplace membership is a separate contract.

The current repository root is the implicit current scope. Additional roots must
be relative, explicitly declared, non-overlapping, and free of symbolic links or
junctions throughout their ancestor and target paths. The checker discovers only
the current root's Git-owned Markdown; other scopes are read on demand. Paths
outside declared roots and `.local` dependencies within any scope are rejected.
Cross-scope roots do not authorize recursive scanning or execution.
Path comparisons are case-insensitive on Windows and ordinal on other platforms;
the latter conservatively rejects mismatched case on case-insensitive volumes.

Missing required scopes fail. Missing optional scopes produce `NOT VALIDATED`
diagnostics for the scope and dependent targets, manifests, and projections.
Exit zero in that case means available structure passed; it does not establish
full workspace qualification. Integrated qualification declares all participating
scopes required. A missing file in an available optional scope still fails.

Markdown inline links and reference definitions resolve as ordinary relative
paths. Angle-wrapped destinations may contain spaces; URI escapes are decoded.
Heading and explicit HTML anchors are checked. Full CommonMark parsing, nested
parentheses in bare destinations, network targets and remote URL checking are
outside this mechanism. Protocol-qualified external URLs retain legacy behavior.

Optional `Canonical scope` metadata declares the owner of a portal's plain
`Canonical` path. That path resolves from the named scope root, with the same
boundary, reparse, existence, anchor and optional-scope checks. The named scope
must be configured explicitly. Without `Canonical scope`, existing metadata
behavior is unchanged; no new pseudo-URI format is introduced.

The [registry schema](../../schemas/documentation/identity-registry.schema.json)
defines qualified identities, aliases and catalog projections. A key contains an
immutable origin namespace, `::`, and local ID. Its current scope/path locates
the canonical owner. Existing Document ID metadata is unchanged and, for a
document identity when present, must match the key suffix. Registry-only IDs
are permitted; item identities require an existing anchor. Alias sources must
exist and target canonical keys directly; chains, cycles and collisions fail.

Optional `locationAliases` records compatibility coordinates after a canonical
identity relocates: `{scope, path, anchor?, target}`. The source is an old
scope-relative file and optional fragment; `target` is the unchanged qualified
canonical key. No new identity key is created, so identity-alias key disjointness
does not apply. Registries that omit this array retain their existing behavior.

Each source coordinate must be unique after path normalization. Paths follow the
platform comparison policy; fragments remain case-sensitive. Source files and
fragments must exist in available scopes. Missing optional scopes are explicitly
not validated. Targets must be direct canonical keys. A source cannot shadow any
current canonical coordinate or overlap an identity alias source, preventing
self-reference, chains and conflicting routes. Ordinary Markdown links still
point to files and fragments; this registry does not rewrite or redirect them.

An optional baseline rejects removed canonical keys, kind changes, removed
aliases and alias target changes. Location changes alone do not alter identity.
For location aliases recorded in the baseline, the normalized old coordinate and
target key must remain. New location aliases are allowed, and the target key's
canonical destination may relocate. Old baselines without location aliases are
valid and impose no retrospective location-alias requirement.
The checker cannot infer whether a relocation was authorized or whether content
semantics were reassigned; that remains an explicit ownership review.

Each catalog projection names canonical source keys and their raw-byte SHA-256.
Changed bytes fail freshness checks. An unavailable optional source is explicitly
not validated. Hash equality is a freshness claim, not semantic catalog accuracy.
The checker writes no files and never activates, installs or registers anything.

## Composition with entry tracking

When `tracking` is also selected, the checker runs both contracts. Cross-scope
links may supply evidence and dependencies, but planning parents, child reports
and record relationships retain the local ownership rules of
[entry tracking](tracking-records.md). Declaring a peer scope never creates a
parallel roadmap or transfers acceptance to that peer.

`-TrackingOnly` limits current-repository discovery to explicitly selected
tracking documents and required/additional paths; declared scope and identity
checks still run. Selected tracking documents cannot be hidden by exclusions.
Markdown fence and anchor handling is shared with the tracking checker.

This reconciliation restores the scoped checker already committed upstream before
the 0.8 branch was integrated. It is classified as a compatible regression
correction (platform patch 0.8.1.0); profile and contract revisions remain unchanged. The workplace definition
advances to revision 9 because its exact platform pin changes; project bindings
remain at profile revision 8. Historical checkpoint pins are never rewritten.
