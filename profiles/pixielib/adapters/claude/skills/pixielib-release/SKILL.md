---
name: pixielib-release
description: Prepare and check a PixieLib version and release under version.json, the package projection, and the owner-run publish workflow.
---

# Prepare a PixieLib release

Resolve the active `pixielib` profile through `project-binding` with the `build`
route and the routes the release contains. Derive `<project-root>` from
`repositoryRoot`. Read `<project-root>/docs/development.md` completely; it owns
the commands, checks, and the release procedure.

- `<project-root>/version.json` owns the version, in four components
  (`void.versioning/2`: below 1.0 a break raises `MINOR`; 1.0 is the owner's
  decision). Raise it once per change set reaching `main`, by its highest-impact
  change, with VAW's `scripts/update-version.ps1` and the exact current version.
  The package `Version` is derived as the first three components; never edit it
  by hand, and never let it disagree with `version.json`.
- Every shared type keeps the same fields, order, and bits in C++ and C#
  (`docs/layout.md`); a change to one side is checked on both.
- Before the publish run, the `GIT_TAG` of the README's `FetchContent`
  example moves to the tag the run will create, because the README goes into
  the package.
- The C++ tests print `all checks passed`; the C# tests too, on `net10.0`;
  `net481` runs only on Windows, in CI.
- Run the profile's validation list before a release and report each result:
  exact counts, configurations, commits, and what was skipped.
- Publishing is the owner's: only the owner runs the publish workflow on GitHub,
  on `main`. A version that reached nuget.org cannot be replaced, only unlisted,
  so a release is checked before that run, never after. A version change grants
  no authority to tag, push, or publish.

Stop and report when the version in `version.json` and the derived package
`Version` disagree, when the tag for the new version already exists, or when a
check failed.
