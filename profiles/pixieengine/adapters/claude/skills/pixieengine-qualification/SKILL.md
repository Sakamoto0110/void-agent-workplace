---
name: pixieengine-qualification
description: Build, test, and qualify a PixieEngine change across its native presets, the editor, and the development channel, with mutation evidence and honest reporting.
---

# Qualify a PixieEngine change

Resolve the active `pixieengine` profile through `project-binding` with the
routes the change touches. Derive `<project-root>` from `repositoryRoot`. Read
`<project-root>/docs/development.md` completely; it owns the commands, presets,
and checks. The profile's `validation` list is the full matrix.

Run the matrix serially, one build or test at a time, from the Visual Studio
developer shell for CMake and CTest:

- `vs2026` and `ci`, each configured, built and tested in Debug and Release;
- the editor (`editor/PixieEditor.slnx`) in Debug and Release;
- the development-channel qualification (`tests/mcp/qualify_mcp.py`) per
  configuration, `--skip-cold` only when the cold project is out of scope;
- the documentation check.

Never run two builds of one tree at once. A test that builds the working tree
(project-code, export) means no edits while CTest runs.

Every fix or new behavior gets a regression. Show the regression can fail: apply
a test-only mutation that removes the fix, see the new checks fail, restore the
source byte for byte, and see them pass. Record the mutation and both results.

Report executed results apart from planned or historical ones, with exact counts,
configurations, commits, and the machine. A step that was skipped or failed is
reported as such, with its output. Rerunning a failure without finding its cause
is reported as an unexplained rerun, not as a pass.

Look, atmosphere, feel, and readability belong to the owner. Without the owner's
review, record visual results as assumed by instruction, never as reviewed.
Reference images are approved only by the owner.

When results are exchanged with another agent, write a VAW validation record
under `<project-root>/.local/vaw/` through the binding runtime, citing the
commit and the commands; the record never replaces the archive's verification.
