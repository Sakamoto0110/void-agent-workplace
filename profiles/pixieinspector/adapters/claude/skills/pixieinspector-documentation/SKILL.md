---
name: pixieinspector-documentation
description: Write, move, archive, or check PixieInspector documentation and commits under the repository's own documentation policy and commit rules.
---

# Maintain PixieInspector documentation

Resolve the active `pixieinspector` profile through `project-binding` with the
`documentation` route and every route the change touches. Derive
`<project-root>` from `repositoryRoot`. Before writing, read completely:

- `<project-root>/docs/governance/documentation-policy.md` (authority, scheduling,
  archive, `.local/`, commits);
- `<project-root>/docs/development.md`;
- `<project-root>/docs/README.md` (the index every new document joins).

The repository owns these rules; this skill only routes to them. When this text
and the repository disagree, the repository wins and the disagreement is reported.

Apply them in every change:

- Every fact has one owner; elsewhere summarize and link. Each document carries
  the metadata header the policy requires.
- `TODO.md` is the only scheduler; work enters it only by an explicit owner
  decision, quoted with its date. `TASKLIST.md` tasks decompose a parent's scope
  and never extend it. Completed work moves to `docs/archive/` with its router row.
- Commit messages are in English and start with one of the policy's prefixes
  (`(feat)`, `(fix)`, `(refactor)`, `(testing)`, `(chore)`, `(docs)`). Code and documentation go in separate commits, and the
  documentation commit cites the code commits' hashes. Commits carry the owner's
  identity only, with no co-author or tool line. History is rewritten only
  before it is pushed. Nothing is pushed, merged, tagged, or published without an
  owner decision for that action; work reaches `main` through a pull request.
- `.local/` is never authority, and versioned documents never link into it. VAW
  coordination records live under `<project-root>/.local/vaw/`.
- Never write the owner's private project names, concepts, or slate into tracked
  files.

Stop and report instead of writing when the change would alter the
documentation policy or the scheduler and archive rules themselves, when an owner
decision would have to be inferred, or when a required read failed.
