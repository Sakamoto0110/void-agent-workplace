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

## Platform storage

Versioned contracts, schemas, capabilities, adapters, profiles, modules,
scripts, tests, and human documentation remain in Void Agent Workplace.
Installed packages are derived artifacts at an explicit destination. Binding
registries and operational records remain machine-local.

No `.docs/` storage or SQLite indexing contract is established here. That
future AI-oriented documentation topology remains a separate design subject.
