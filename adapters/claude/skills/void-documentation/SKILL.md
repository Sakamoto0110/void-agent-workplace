---
name: void-documentation
description: Maintain VAW planning relationships, findings, confirmed issues and change history when updating tracked work or its durable records.
---

# Maintain planning and records

Use the profile's existing documentation paths and scope owners. Read the declared
`void.planning/1` contract for planning updates and `void.documentation-records/1`
for findings, issues or historical changes. Discovery returns their actual paths
in both source and installed packages.

Keep one hierarchy: hierarchical ROADMAP -> TODO -> optional TASKLIST. Individual
tasks and TODOs update local status. A complete TASKLIST reports once to its TODO;
a complete TODO group reports once to its roadmap item. A report does not accept
the parent: check the parent's own acceptance criteria. Do not create a campaign
or runtime workflow for these status updates. Campaigns remain frozen.

Record suspicious observations in FINDINGS and confirmed problems in ISSUES.
Neither creates scheduled work automatically. On roadmap completion, HISTORY
owns new closure context and evidence; a human-facing CHANGELOG may link to it
with the same change ID and minute. Do not produce entries per task or TODO.
Keep existing standalone closure records and legacy entries intact.

Adopt the opt-in Markdown tracking format only for explicitly selected documents.
Keep old content before the adoption marker, including missing historical dates;
never infer timestamps, parentage, issue confirmation or completed acceptance.
Preserve IDs and links. A reopened group retires its prior report through HISTORY;
a later completion uses a new report ID. Reopening never rewrites an old closure.

Read `authority.documentationTrackingConfiguration` from the resolved profile.
It names the repository-relative configuration and selected scope;
`authority.documentationTrackingGuide` explains its owner and legacy boundaries.
If these are absent, report tracking as unconfigured and use the existing legacy
checks. Selecting the capability alone does not adopt a document scope.

Run the structural checker with that explicit configuration after edits:
`pwsh -NoProfile -File <checkdocs.ps1> -RepositoryPath <repository> -ConfigPath <config> -TrackingOnly`.
In source, the checker is `scripts/checkdocs.ps1` at the VAW root. In a package,
it is `../project-binding/scripts/checkdocs.ps1` relative to this skill directory.
Use `-IncludeUntracked` for new files when needed. Report structural results
separately from acceptance evidence; the checker cannot judge whether a claim is true.
