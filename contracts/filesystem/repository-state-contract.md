# Repository and filesystem state contract

Contract ID: `void.repository-state/1`

Repository observations record the canonical Git root, branch or detached
state, `HEAD`, tracked changes, untracked paths, and whether the tree is clean.
They are evidence for the observed instant and do not grant mutation authority.

Manifest paths are relative, use forward slashes in durable records, reject
parent traversal and drive-qualified input, and must resolve inside their
owning root. Contract JSON is strict UTF-8, optionally prefixed with a UTF-8
BOM; malformed bytes and other encodings are rejected. Durable local JSON
writes use a temporary sibling followed by atomic replacement, and content
fingerprints use SHA-256.

Versioned platform definitions, derived installed packages, machine-local
mutable state, and independently versioned project content are separate storage
zones. A project-family classification does not change Git, remote, push,
publication, or external-service authorization.
