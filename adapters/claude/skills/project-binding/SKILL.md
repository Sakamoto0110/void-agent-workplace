---
name: project-binding
description: Resolve the current repository to a pinned Void profile and load Claude-native capability skills without placing agent configuration in the target project.
---

# Load the bound project profile

The paths below are relative to the directory containing this installed
`SKILL.md`, not the working repository. The bundled runtime is `scripts/runtime`;
the package root is `..`, relative to this skill directory.

Invoke `scripts/resolve-project-binding.ps1 -RepositoryPath <repository-root>`
with the supplied `-BindingsPath` when provided, and require `bound`. Report any
remote, binding, revision, identity, or compatibility failure exactly; never
repair it by assumption.

Read the returned `profilePath` and `compositionPath`, then discover both layers:

1. Read `scripts/runtime/capabilities/registry.json` and
   `scripts/runtime/adapters/claude/manifest.json`. The composition selects exact
   capability IDs and versions; the global Claude manifest maps them to native
   skills. Select skills whose capabilities all belong to that composition at
   the declared versions. Each selected capability requiring a skill must have
   exactly one selected native provider.
2. Read the returned `adapterRegistryPath`. This registry adds project-specific
   skills with an `adapters.claude` entry; it does not list or replace the global
   Claude skills. Combine these entries with the global selection.

Read `../void-package.json` for the exact platform version and installed skill
inventory. Build a reading checklist from the combined selection: each native
skill and distinct required contract gets its resolved installed path and starts
as pending. For every selected `declaredName`, read the complete installed
`../<declaredName>/SKILL.md`; this entry skill already counts if fully read.
Use these native paths rather than alternate copies in the bundled runtime.

Read the selected entries' `readContracts` completely. Resolve platform contract
IDs through the capability registry's `contractIds` and `contractPaths`, with
paths relative to `scripts/runtime`. Resolve profile-owned contracts through
the profile registry's `sharedContracts`, with paths relative to the directory
containing the returned `profilePath`. Follow the skills and contracts for any
additional task-required references or schemas.

Finish this checklist before project work or workflow/checkpoint writes. Mark
an entry read only after a successful tool result returned its complete content;
for chunked reads, cover the entire file. A manifest entry, file hash, prior
familiarity, or a plan to read is not a completed read. Keep the tool call or
returned line ranges with each entry. Required contracts remain in the checklist
even when their capability is frozen or not exercised by the current task.

Stop and report missing resources, uncovered capabilities, or disagreement
between the selection and installed inventory. If a selected read fails or
remains incomplete, report the pending paths and stop before project work.
Before reporting completion, reconcile the checklist against the selected
inventory again and describe only reads supported by the returned content.
Keep this checklist in the session report or authorized local evidence area;
it is reading evidence, not a new shared record or mutation authority.

Reconfirm authority routes and evidence boundaries before continuing inherited
work. A successful resolution proves identity and compatibility only; it is not
permission to mutate or publish. Capability selection alone does not establish
that its operations are currently authorized; apply the selected contracts.
