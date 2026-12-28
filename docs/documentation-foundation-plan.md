# Block 10 · Documentation foundation

[Roadmap](ROADMAP.md#documentation-foundation) · [Tasks](TODO.md#establish-the-document-set) · [Next campaign](workspace-composition-plan.md)

**Status:** T25 through T28 completed in source and isolated qualification.
Start with the [outcome](HISTORY.md#documentation-foundation-outcome),
[attempts](VALIDATIONS.md) and [operator instructions](../contracts/documentation/documentation-foundation.md).
The [Block 11 authority review](workspace-composition-plan.md) is tracked
separately. No consumer rollout is part of this result.

## Purpose

An agent investigating a large project should know where to record an
observation, how to investigate it independently, what a validation must
prove and how to resume after a context reset. A reader can follow the
same record in Markdown on a fresh checkout. A search index is optional.

Start with VAW itself and disposable examples. Keep other repositories,
installed clients, package selections, remote identities, runtime versions,
databases, user grants and production indexes untouched.

## Record ownership

| Document | Authoritative content | Workspace scope |
| --- | --- | --- |
| README.md | Purpose, audience and entry points | How the products fit together |
| ROADMAP.md | Direction and acceptance | Shared outcomes and dependencies |
| TODO.md | Accepted work with a parent | Work requiring coordinated delivery |
| FINDINGS.md | Observations, hypotheses and decisions | Suspicions crossing a project boundary |
| ISSUES.md | Confirmed problems and investigation reports | Confirmed integration faults |
| VALIDATION_REQUIREMENTS.md | Required targets, scenarios, expected failures and acceptance | Contracts between members |
| VALIDATIONS.md | Dated attempts, revisions, results, gaps and replay evidence | Results of integrated scenarios |
| CHANGELOG.md | Dated effects for consumers | One release narrative across members |

Each record has one writer scope. A module owns local facts, a project owns
cross-module facts and a workspace owns cross-project facts. A workspace can
also display a read-only union of approved members with source attribution.
Partial coverage must be visible. Never clone editable status into a parent.
Aggregate public changes through the [release contract](../contracts/changelog/changelog-contract.md).
Preserve private history links in the tracking layer and remove them from
public release copy. Keep existing HISTORY and TASKLIST records.

## Execution and evidence

1. **T25 · Placement.** Supply eight English templates, stable record
   conventions and a reviewable opt-in creation path. Map existing paths.
   Use one naming convention for validation requirements. Preserve existing
   documents byte for byte and block conflicting names or unsafe destinations.
   Exercise standalone and workspace layouts. A second run must do no work.
2. **T26 · Lifecycle.** Carry an observation through an individual
   investigation. Distinguish confirmed behavior, dismissed suspicion,
   documented limitation, inconclusive result and confirmed defect.
   Retain the original and link the investigation outcome. A confirmed
   defect needs evidence and a report. Scheduling it is a separate choice.
   Capture acceptance criteria before execution. Keep separate attempt IDs,
   timestamps, environment, revision, tree state, seed, expected and actual
   results, evidence and gaps. Check missing references, duplicate identities,
   partial coverage and failed attempts. Preserve existing tracking semantics.
3. **T27 · Retrieval.** Index stable scoped blocks by raw UTF-8 byte offset
   and length. Use explicit end markers for new blocks. Preserve ordinary
   Markdown and legacy readers. Check scope, access, revision and content
   before delivery. Exercise Unicode, BOM, CRLF, code fences, truncated or
   duplicate markers, shifted offsets and same-size replacements. Refuse stale
   results. Keep private derived data local, regenerable and outside templates.
4. **T28 · Rehearsal.** Run the whole path in isolated synthetic projects
   with colliding local IDs, one cross-project case and a missing or revoked
   member. Verify one authoritative issue and one attributed workspace view.
   Check that no template becomes a finding. Repeat the VAW documentation
   checks and record measured scope, revision, exclusions and recovery steps.

Use the existing [tracking](../contracts/documentation/tracking-records.md)
and [search](policies/documentation-search.md) boundaries. Keep retrieval by
known ID independent of ranked discovery. A compact rendering for agents
may be regenerated from approved sources. It cannot grant access, overwrite
a historical record or authorize its own reinjection.

## Repeat the qualification

Run from VAW under PowerShell 7 on Windows. Use a fresh disposable build
directory. The synthetic rehearsal generates its own registrations and
stores. Keep the outputs outside any package.

```powershell
$artifacts = Join-Path $PWD '.local/documentation-check'
./scripts/checkdocs.ps1 -RepositoryPath . -ConfigPath docs/checkdocs.json -TrackingOnly
./tests/DocumentationPack.Tests.ps1
./tests/DocumentationRecords.Tests.ps1
./tests/DocumentationTracking.Tests.ps1
dotnet build apps/Vaw.Instances/Vaw.Instances.csproj -c Release --artifacts-path $artifacts
dotnet build tests/DataLab/DataLab.csproj -c Release --artifacts-path $artifacts
$lab = Join-Path $artifacts 'bin/DataLab/release/DataLab.exe'
& $lab blocks
& $lab test
& $lab instances
./tests/DocumentationFoundation.Tests.ps1 -InstanceCli (Join-Path $artifacts 'bin/Vaw.Instances/release/Vaw.Instances.exe')
```

On a clean checkout of the reviewed sources, run the inventory and the
offline reinjection regression. The snapshot command checks the revision,
incremental reuse and every listed record against the source bytes.

```powershell
./tests/DocumentationInventory.Tests.ps1
$snapshot = Join-Path $artifacts 'new-snapshot'
& $lab search $snapshot $PWD.Path
./tests/DocumentWorkflow.Tests.ps1 -DataLab $lab -Snapshot $snapshot
```

## Restart instructions

After compaction, check the active topic, diff and owner messages. Read the
first incomplete task in the [task register](TODO.md#establish-the-document-set)
and its most recent evidence before resuming. Preserve both campaigns.
Review the handoff at the end of this block. Changes to membership,
dependency resolution, installation discovery, repositories and publication
belong to Block 11 or later owner decisions. They are outside this block.
