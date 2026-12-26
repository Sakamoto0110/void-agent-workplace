# Filesystem ownership

## Project family root

`projects/` is a machine-local grouping root, not one versioned project. It is
ignored by the Void Agent Workplace repository because every project below it
owns an independent repository and history.

The current families are:

- `projects/Neko/`: managed projects;
- `projects/Pixie/`: managed projects; and
- `projects/Unmanaged/`: hand-written projects.

For a managed project, agents may create, edit, move, and remove project content
within the requested work. That classification does not authorize remote
creation, push, publication, visibility changes, deployment, or external
communication.

For an unmanaged project, the default role is review, diagnosis, explanation,
or narrow assistance. Content changes require an explicit request that includes
the intended project and scope.

Family classification does not replace the active repository's own authority,
instructions, branch protections, or release rules.

## Workplace folders

A workplace binding may cover a folder whose immediate children are its project
repositories, and that folder need not be a family root. VAW writes nothing into
the folder or its repositories when registering or resolving a workplace. The
folder must not itself be a Git repository. Only immediate children are searched,
so a repository nested below an ordinary folder is not detected.

## Platform storage

Versioned generic contracts, schemas, capabilities, reusable adapters, modules,
scripts, synthetic tests and human documentation remain in Void Agent Workplace.
Concrete consumer profiles and workplace definitions belong to external workspace
configuration; see [external profiles](external-profiles.md). Installed packages are derived artifacts at an explicit destination.
Binding registries and operational records remain machine-local. The workplace
registry, `workplace-bindings.json`, sits beside `bindings.json`.

The shared validation store is machine-local state under the platform data root,
`shared-store/` by default, with an explicit `-StoreRoot` for another volume:

```text
shared-store/
|-- blobs/<xx>/<sha256>   one read-only file per unique content
|-- entries/<hash>.json   sealed manifests, addressed by the hash of their key
`-- attempts/<id>.json    which attempt mounted, adopted, or registered a build tree, and where
```

A blob's hard link count shows whether anything outside the store still uses it.
The [build artifact contract](../contracts/cleanup/build-artifacts.md) keeps
the store outside producer release. The runtime reads the owner's version 2
`cleanup-policy.json` under the data root in report mode. It saves a snapshot
in `build-seeds/<artifactId>.json` beside the durable seed before the producer
starts a build. Keep both files and the validation evidence outside disposable
storage.

An explicit `finish-output -Apply` uses `cleanup/sweep.lock` and
`cleanup/receipts/output-<id>.json` under the data root for coordination and
recovery. The lock retains its historical name. No general sweep runs.

No `.docs/` storage or SQLite indexing contract is established here. That
future AI-oriented documentation topology remains a separate design subject.
