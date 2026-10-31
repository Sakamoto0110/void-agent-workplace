---
name: pixieengine-documentation
description: Write, move, archive, or check PixieEngine documentation and commits under the repository's own documentation policy, scheduler rules, and privacy limits.
---

# Maintain PixieEngine documentation

Resolve the active `pixieengine` profile through `project-binding` with the
`documentation` route and every route the change touches. Derive
`<project-root>` from `repositoryRoot`. Before writing, read completely:

- `<project-root>/docs/governance/documentation-policy.md` (authority, scheduling,
  archive, commit rules);
- `<project-root>/docs/development.md` (checks before a commit, commits and pushes);
- `<project-root>/docs/README.md` (the index every new document joins).

The repository owns these rules; this skill only routes to them. When this text
and the repository disagree, the repository wins and the disagreement is reported.

Apply them in every change:

- Every fact has one owner; elsewhere summarize and link. Each document carries
  the full metadata header (`Document ID`, `Schema version`, `Kind`, `Lifecycle`,
  `Subject`, `Surface`, `Boundary`, `Authority role`, `Mutation`, `Indexing`).
- `TODO.md` is the only scheduler; work enters it only by an explicit owner
  decision, quoted with its date. `TASKLIST.md` tasks decompose a parent's scope
  and never extend it. A parent closes only when every task is `done` or
  `dropped` with a reason.
- On completion, move the entry and its tasklist section to `docs/archive/` as a
  record with verification and the delivering commits, add the router row, and
  leave a one-line pointer in `TODO.md`.
- Code and documentation go in separate commits with the `(feat)`, `(fix)`,
  `(docs)` style prefixes, under the owner's identity only, with no AI
  attribution line. Nothing is pushed, merged, tagged, or published without an
  owner decision for that action.
- Run `scripts/check_docs.py` (`py` on Windows) before a documentation commit.
  Problems that come only from untracked worktrees under `.claude/worktrees/`
  are reported, not fixed by deleting them.
- Never write the owner's private project names, concepts, or slate into tracked
  files; they live under `.local/`.
- VAW coordination records (workflow, checkpoints, premises, validation) live
  under `<project-root>/.local/vaw/` and are never authority; they point to the
  repository's documents and commits.

Stop and report instead of writing when the change would alter the documentation
policy, the scheduler rules, or the archive model itself, when an owner decision
would have to be inferred, or when a required read failed.
