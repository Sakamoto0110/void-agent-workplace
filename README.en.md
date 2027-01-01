# Void Agent Workplace

[Guia em português](README.md) · [Download VAW 1.0.0 for Windows x64](https://github.com/Sakamoto0110/void-agent-workplace/releases/tag/v1.0.0)

Void Agent Workplace is a versioned, agent-neutral control plane for local AI
work. It binds a Git repository to a pinned project profile, composes shared
capabilities, and installs native Codex or Claude skills with explicit package destinations
and project-local registration records.

The project locator lives in the consumer's `.governance/profile.json`. Private
definitions belong under `profiles/<profile-id>/` in the selected runtime.
Keep existing workspace pins intact. See the [storage and identity contract](docs/stabilization-017.md).

**[VAW 1.0.0](docs/release-1.0.md)** is the first stable Windows x64 release. The canonical
version is `1.0.0.0`. Read the [compatibility promise](docs/versioning.md#the-1x-compatibility-promise)
before upgrading. For new installations, use a clean checkout or the
portable package in a new folder. Keep existing installations on their
matching runtime until a separate transition is approved. A 1.0 reader
can [inspect a 0.17 selection](docs/agent-transition.md#preservation-and-boundaries)
without changing it. Updating this source checkout alone cannot migrate a workspace.

The **Codex–Claude MCP Bridge 1.3.0** is stable for the RC1 workflows.
Setup shows saved chats, listening status and the repositories covered by each
pairing. The Bridge routes conversations to [local stores](tools/databases/README.md)
owned by each workspace or standalone project. The runtime keeps the
installation directory and administrative events.

A saved pairing can outlive a listening session. Use
[Diagnostics](apps/Vaw.Setup/README.md#diagnostics-and-retention) to verify delivery
or [resume a conversation](apps/Vaw.Setup/README.md#resume-or-end-a-conversation).

## Build the Windows tools

On Windows x64, install Git for Windows and double-click **`tools\Build.bat`**
in a clean clone. The window stays open so you can read the result.
To build from a terminal, run the same script from the root of the clone.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Build.ps1
```

Open **`tools\Vaw.Setup.exe`** to launch VAW Control Center. The script also
installs the MCP Bridge and the deployment host. It verifies a portable
PowerShell 7 for Setup and uses an available .NET 10 SDK. Missing dependencies
are downloaded into the clone and checked against pinned hashes. The first
build needs internet access for downloads and NuGet restore.

Close these tools before rebuilding after a pull. Updates can change the
deployment host digest. Review any installation that pins the previous host.
The build never deploys a project or registers MCP clients.
See [installed tools and recovery](tools/README.md) for paths and details.

## Ownership model

The topology is capability-first:

```text
shared contracts and schemas
    -> exact-version capability composition
    -> native Codex, Claude, or future-agent skills
    -> pinned project-specific skills and authority routes
    -> installed, self-contained adapter package
```

Native skills do not need identical prose or execution order. Their durable
coordination output does need to satisfy the same shared multi-agent record
contract exactly. Profiles may add native project skills, but cannot redefine
platform state or record semantics.

Durable validation, documentation, and package records have closed payloads.
Read them through `scripts/read-record.ps1`; documentation additionally requires
`-DocumentationSchemaPath` from the trusted active profile. Native procedures
may differ, but no agent-specific output translation is permitted. See the
[shared record contract](contracts/multi-agent/record-contract.md).

## Current platform capabilities

- [installation lifecycle](contracts/binding/installation-lifecycle.md) with pause,
  resume and read-only update, relocation and removal plans during stabilization
- project binding and skill discovery;
- [workspace composition](contracts/binding/workspace-composition.md) for
  rebuilding solutions from independent repositories and pinned packages;
- [installation check](contracts/binding/installation-check.md) (`vaw.ps1 check`)
  for project bindings, workspace membership, selected packages, installed skill
  catalogs, and recorded baseline state;
- opt-in baseline management with exact artifact identity, execution-workspace
  admission, consumer adoption and governed operation receipts
  ([baseline management](docs/baseline.md));
- opt-in baseline propagation that applies an approved manual notice through
  declared consumer recipes, with per-workspace outcomes and bounded retry
  ([explicit propagation](docs/baseline.md#explicit-propagation));
- shared JSON Schema validation;
- versioned workflow state machines;
- cooperative pause and later resumption through validated checkpoints;
- campaign artifacts retained for inspection; planning, execution, and new
  campaign records are temporarily frozen by owner decision;
- reusable premise evaluation, freshness, and contradiction rules;
- contained paths, strict UTF-8 JSON, atomic local writes, and SHA-256 hashes;
- four-component internal product versioning with a three-component public
  projection;
- cross-agent read/write contracts;
- a machine-local shared store so validation attempts reuse sealed immutable
  inputs instead of copying them
  ([validation workspace contract](contracts/validation-workspace/shared-input-contract.md));
- [build artifacts](docs/workspace-cleanup.md) with a durable recipe registered
  before each build or publish, read-only storage reports and explicit
  [release of one validated intermediate](docs/workspace-cleanup.md#build-and-publish-intermediates)
  under an existing owner grant. No general sweep runs.
- [workspace lifecycle plan](docs/workspace-lifecycle-plan.md) for branch and
  worktree policy, shared validation inputs, and fixture retention;
- [project-local worktree links](contracts/worktrees/worktree-links.md) for live
  access to Codex and Claude checkouts under the project's `worktrees/` folder;
- [project and workspace deployment](contracts/deployment/deployment.md) with a runtime owner decision, per-attempt installation approval, dependency validation, CI gates and coordinated recovery. The [retired route](contracts/deployment/workspace-deployment.md) supports historical status and cleanup reports only.
- opt-in execution control with prerequisite gates and bounded recovery
  ([implementation candidate; independent qualification pending](docs/execution-controller.md)); and
- staged, collision-safe packaging and platform validation.

The current topology deliberately does not implement a general template
system, forced-interruption recovery, agent-driven project creation, the future
`.docs/` versus `docs/` documentation split, or a universal code-writing
standard.

## Project families

An optional, ignored `projects/` directory can group independent repositories. For example, a team might use these folders.

```text
projects/
|-- Services/    example managed service repositories
|-- Clients/     example managed client repositories
`-- Unmanaged/   review and assistance by default
```

Each project beneath those families owns its own repository and version
history. Managed status concerns project contents only; remote creation, push,
publication, visibility, and external services still require their own
authority. See `docs/filesystem.md`.

## Binding and installation

Initialize a governance directory from the VAW source checkout in PowerShell 7.
Name the exact Git repository root for `Project` or the folder containing the
member repositories for `Workspace`.

```powershell
./Activate.ps1 -Type Project -Root C:\path\to\project
./Activate.ps1 -Type Workspace -Root C:\path\to\workspace
```

Both forms use `.governance` inside the selected root and reuse an existing
directory. Workspace layout reports member governance paths in project-first
order. `-ResolveOnly` reports the paths without creating a directory.

Standalone project activation binds a profile and installs the available
adapters and capabilities by default. Use `-Adapter` and `-Capability` to
select them, or `-RegisterOnly` to register the location. A checkout without
a remote can use a local profile. A remote binding pins the configured remote
identity to an exact profile revision in the machine-local registry. Resolution
runs locally and never creates or changes a remote.

```powershell
.\scripts\register-project-binding.ps1 `
    -RepositoryPath C:\path\to\project `
    -RemoteName origin `
    -ProfileId example `
    -ProfileRevision 1 `
    -ProfilesPath C:\workspace\.governance\profiles

.\scripts\resolve-project-binding.ps1 -RepositoryPath C:\path\to\project `
    -ProfilesPath C:\workspace\.governance\profiles
```

Install a self-contained native package only into an explicit destination:

```powershell
.\scripts\install-profile-adapter.ps1 `
    -RepositoryPath C:\path\to\project `
    -Adapter codex `
    -DestinationRoot C:\path\to\isolated-skills `
    -ProfilesPath C:\workspace\.governance\profiles
```

The package contains native global and project skills, exact capability and
contract metadata, schemas, runtime modules, lifecycle scripts, and a copy of
the pinned profile. It refuses destination collisions and does not install into
personal Codex or Claude roots by default.

Project and workplace activation write `project-binding/activation.md` in each
installed package with the absolute VAW command paths and binding registry. Use
the commands in that file from any working directory and name the repository
explicitly when working outside it. Installed binding and skill commands use the
same registry automatically. Activate again after relocating an installation.

General generation switching remains under the [stabilization hold](docs/stabilization-017.md).
For a same-revision workspace refresh, use **Installations → Check adapters**
or `./vaw.ps1 update -Id <id> -AdaptersOnly -Check` in the source checkout.
Follow the [adapter procedure](docs/agent-transition.md#refresh-all-workspace-adapters)
to prepare, review, apply or recover the complete set of member adapters.

## Workplace binding

A workplace is a folder holding one or more project repositories that must stay
aligned. Declare it in the workspace configuration `workplaces/<id>/workplace.json`, pinning the platform version
and the profile revision its members share:

```json
{
  "$schema": "../../schemas/platform/workplace.schema.json",
  "schemaVersion": 1,
  "id": "example",
  "revision": "1",
  "displayName": "Example",
  "platformVersion": "1.2.3.4",
  "profileRevision": "1",
  "members": [
    { "profileId": "first-project", "remoteName": "origin" },
    { "profileId": "second-project", "remoteName": "origin" }
  ]
}
```

Registering also creates each member's project binding:

```powershell
.\scripts\register-workplace-binding.ps1 `
    -WorkplacePath C:\path\to\folder `
    -WorkplaceId example `
    -WorkplaceRevision 1

.\scripts\resolve-workplace-binding.ps1 -WorkplacePath C:\path\to\folder
```

Both commands block with `workplace_misaligned` and list every finding when the
platform version, profile revisions, capabilities, project bindings, or membership
differ. A repository in the folder that is not a declared member also blocks. Commits,
branches, product versions, and dependencies are not compared.

For artifact/source alignment, select the separate `baseline-management/1`
capability and integrate the project's actual build/test/load operations. A
successful workplace binding alone is not baseline admission. Each worktree or
validation attempt remains a distinct execution workspace; see
[baseline management](docs/baseline.md).

To include installed packages in the check, install one per member with
`-WorkplaceId` and pass their roots through `-PackageRoot`. Such a package also lets
an agent perform the binding: `register-workplace-binding.ps1 -WorkplacePath <folder>`
takes the workplace and revision from the package's pin.

From a source checkout, one command does all of it: it registers the folder, installs
one package per member and agent, and resolves the folder with those packages.
`{repository}`, `{profile}`, and `{agent}` place each package, and every destination
must differ. A matching package is kept, a different one is replaced only with
`-Replace`, and `-WhatIf` writes nothing. It never passes `-Force`, so a conflicting
binding stops for the owner.

```powershell
.\scripts\bind-workplace.ps1 -WorkplacePath C:\path\to\folder `
    -WorkplaceId example -WorkplaceRevision 1 -Adapter codex, claude `
    -ProfilesPath C:\path\to\configuration\profiles `
    -WorkplacesPath C:\path\to\configuration\workplaces `
    -DestinationTemplate 'C:\path\to\packages\{profile}\{agent}'
```

To change the members of a workplace from a source checkout, put the repository in the
folder, or take it out, and then run one of these:

```powershell
.\scripts\add-workplace-member.ps1 -WorkplacePath C:\path\to\folder `
    -WorkplaceId example -ExpectedWorkplaceRevision 1 `
    -ProfileId third-project -RemoteName origin

.\scripts\remove-workplace-member.ps1 -WorkplacePath C:\path\to\folder `
    -WorkplaceId example -ExpectedWorkplaceRevision 2 `
    -ProfileId third-project
```

Each one increments the revision and refuses to write if the result would be
misaligned. Removing retains that project's independent binding on this machine. VAW never
moves or deletes the folder, and it does not commit the changed definition. Afterwards,
replace each member's package by adding `-Replace` to the installation command. See the
[workplace binding contract](contracts/binding/workplace-binding-contract.md).

Workplaces can declare [shared governance](contracts/binding/workplace-binding-contract.md#hierarchical-governance)
while keeping every member profile. A [governed controller session](contracts/execution/controller-contract.md#workplace-governance)
requires workspace authority before project authority and applies shared
operation blocks to the selected controller policy.

## Skill catalog and on-demand instructions

From the source checkout, specify the agent and the bound target repository:

```powershell
.\vaw.ps1 skills list -Agent codex -RepositoryPath C:\path\to\project
.\vaw.ps1 skills show void-workflow -Agent codex -RepositoryPath C:\path\to\project
```

Both commands accept `-BindingsPath` for an existing local registry and `-Json`
for structured output. `-RepositoryPath` defaults to the current directory.
There is no `vaw.exe` yet; this entrypoint requires PowerShell 7.
For example, from a project two directories below the VAW root, use
`../../vaw.ps1 skills list -Agent codex`.

New adapter installations include `project-binding/vaw.ps1` with the same
commands. They infer their agent and use their bundled, pinned profile. Source
commands also accept `-ProfilesPath`; installed commands reject that override.
Existing installations and in-progress sessions are not migrated by source edits.

When following `project-binding` instructions returned by `skills show`, use the
skill file's location to choose the command root. Source skills under
`adapters/<agent>/skills/project-binding` use the checkout-root `vaw.ps1` and
`scripts/resolve-project-binding.ps1`; installed skills use their own copies.
`adapters/shared/project-binding` is a packaging template, not a runnable package.
Pass `-Agent codex` or `-Agent claude` explicitly when using source discovery.
Use the current PowerShell 7 host or resolve `pwsh` through PATH; do not assume
a fixed Program Files installation directory.

`list` emits names and descriptions, without skill bodies or contract contents.
`show <name>` returns one skill's instructions and declared contract/schema
paths. It does not execute the skill or read those dependencies into context.
Load the skill for a relevant task or an explicit request, then read the
dependencies needed by its operation. Binding and common project working
agreements still apply; availability does not require reading every skill.
Catalog commands check binding and selection metadata, not the full platform
or instruction compliance. They do not modify the repository or registry.

The catalog checks common project requirements and reports that limited scope
as `bindingCompatibility`. Missing authority files belonging only to an unrelated
route do not prevent discovery. Before work, check every applicable route:

```powershell
.\scripts\resolve-project-binding.ps1 -RepositoryPath C:\path\to\project `
    -ProfilesPath C:\workspace\.governance\profiles `
    -CompatibilityScope Routes -RouteId inspection
```

`-CompatibilityScope Common` is available for bootstrap; scoped success is
`bound_scoped` with explicit checked/unchecked route IDs. Without the option,
resolution retains full compatibility and the `bound` status. Registration may
explicitly use Common while routes are pending; default registration and the
installation CLI still require all routes. See the
[binding contract](contracts/binding/project-binding-contract.md).

An unavailable skill header produces a partial list with explicit diagnostics;
other usable entries remain visible. `show` reports missing dependency files
alongside the requested instructions. JSON responses expose `complete` and
`diagnostics`; successful inspection does not establish operation readiness.
The relevant operation still requires its contracts and validating API. See the
[discovery contract](contracts/skills/discovery-contract.md) for the exact boundary.

During setup, reuse explicit project settings and ask for missing choices that
the current task actually needs. Record accepted answers in the project's
existing configuration or common working-agreement document for later sessions.
Suggested defaults remain pending until the owner chooses them.

## Desktop setup

[VAW Control Center](apps/Vaw.Setup/README.md) is a portable Windows client for discovering
and managing VAW project and workspace installations. It includes optional Git
inventory, artifact reports, and a local MCP bridge for paired Codex and Claude
conversations.

Git excludes installed binaries. [Build the tools](#build-the-windows-tools)
for use in this checkout or [package Control Center separately](apps/Vaw.Setup/README.md#build)
for a portable distribution.

## Repository layout

```text
contracts/       agent-neutral semantic and output contracts
schemas/         platform and durable-record JSON Schemas
capabilities/    versioned capability catalog and state machines
adapters/        authored native Codex and Claude skills
profiles/        project composition, routing, and native extensions
workplaces/      optional external workspace definitions
version.json     canonical four-component VAW product version
src/             deterministic PowerShell implementations
scripts/         user-facing lifecycle commands
apps/            source for the desktop client, Bridge and deployment host
tools/           build entry point, installed executables and supporting files
tests/           generic synthetic and named-profile integration evidence
docs/            current human-readable architecture and history
projects/        ignored roots for independently versioned project families
```

Run the network-free platform checks with PowerShell 7 (7.5 or later for baseline
management):

```powershell
.\tests\Platform.Tests.ps1
.\tests\Controller.Tests.ps1
.\tests\ControllerTransport.Tests.ps1
.\tests\Versioning.Tests.ps1
.\tests\Filesystem.Tests.ps1
.\tests\Records.Tests.ps1
.\tests\Binding.Tests.ps1
.\tests\RouteCompatibility.Tests.ps1
.\tests\WorkplaceBinding.Tests.ps1
.\tests\Adapter.Tests.ps1
.\tests\BaselineAdapters.Tests.ps1
.\tests\BaselinePropagationAdapters.Tests.ps1
.\tests\SkillDiscovery.Tests.ps1
.\tests\StateContinuity.Tests.ps1
.\tests\WorkflowPersistence.Tests.ps1
.\tests\CheckpointScope.Tests.ps1
.\tests\CampaignPremise.Tests.ps1
.\tests\ValidationWorkspace.Tests.ps1
.\tests\WorkspaceCleanup.Tests.ps1
.\tests\WorkspaceCleanupV2.Tests.ps1
.\tests\BuildOutput.Tests.ps1
.\tests\ChangelogHistory.Tests.ps1
.\tests\ReleaseNotes.Tests.ps1
```

Documentation records are tested with synthetic profiles:

```powershell
.\tests\DocumentationRecord.Tests.ps1 # Synthetic profile schemas
 # Consumer integration tests live with the external workspace profiles.
```

## Documentation planning and verification

Use the [planning and closure contract](contracts/documentation/planning-and-closure.md).
Consumer profiles are [workspace-owned](docs/external-profiles.md). Run
`pwsh -File scripts/checkdocs.ps1 -RepositoryPath <repository> -ConfigPath <config>`
for structural checks. `tests/CheckDocs.Tests.ps1` covers negative cases.

### Start or adopt the eight documents

Preview the [documentation pack](contracts/documentation/documentation-foundation.md)
from a VAW checkout with PowerShell 7. Set `$target` to an existing project
or workspace directory. Choose `workspace` for shared integration work.

```powershell
$options = @{ RepositoryPath = $target; Scope = 'project'; ConfigPath = 'docs/tracking.json' }
./scripts/documentation-pack.ps1 @options
# After reviewing the proposed paths
./scripts/documentation-pack.ps1 @options -Apply
./scripts/checkdocs.ps1 -RepositoryPath $target -ConfigPath (Join-Path $target $options.ConfigPath) -TrackingOnly
```

VAW uses its own [roadmap](docs/ROADMAP.md), [tasks](docs/TODO.md),
[findings](docs/FINDINGS.md), [issues](docs/ISSUES.md),
[acceptance criteria](docs/VALIDATION_REQUIREMENTS.md),
[validation attempts](docs/VALIDATIONS.md) and [change register](docs/CHANGELOG.md)
alongside this README. Use the existing `docs/checkdocs.json` here.
An [approved local index](tools/databases/README.md#reviewed-documentation)
also supports lookup by scope and record ID.

The opt-in [tracking record contract](contracts/documentation/tracking-records.md)
distinguishes FINDINGS, ISSUES, CHANGELOG and HISTORY. Select
`documentation-tracking/1` to discover the native `void-documentation` skill.
The [complete example](examples/documentation/tracking/README.md) includes a
hierarchical roadmap, six TODOs, optional tasklists, consolidated reports and
preserved legacy entries. `tests/DocumentationTracking.Tests.ps1` checks the
relationships and historical boundaries. See the [0.8 adoption procedure](docs/upgrade-0.8.md)
before changing a consumer's profiles, bindings or packages.

## GitHub changelogs

Start with a private inventory of the delivery range. Use the last confirmed
release as the base or omit `-From` for a first release.

```powershell
$range = ./scripts/changelog.ps1 history -Repository . -From $base -To HEAD | ConvertFrom-Json
```

Group related commits by their effect on the reader. The [worked example](docs/release-notes-review.md)
shows how to generate [public Markdown](examples/changelog/Harbor.md) and a
separate private record, then check a saved file. The optional
[`changelog/1` capability](contracts/changelog/changelog-contract.md) provides
`void-changelog` for Codex and Claude when selected by a profile. Neither
the command nor the skill publishes releases.

## Local installation transitions

A configured installation exposes `operations/installation.ps1` for read-only
selection discovery. See [agent transition guidance](docs/agent-transition.md)
for fresh sessions, prior contexts, maintenance windows and retained copies.

`vaw.ps1 installation status` is a read-only health check that prints one compact
JSON object (about 0.5 KB, no timestamps, stable key order) with the selected
platform and generation, package inventory, referenced paths, registry mirrors,
maintenance window and the state of the tree, plus an `etag`. `-Detail <section>`
(`references`, `packages`, `registry`, `tree`) returns one section in full, and
`-IfNotChanged <etag>` answers `{"unchanged":true}` when nothing changed. Exit
codes: 0 ok, 10 warnings only, 11 errors, 4 no selection configured, 12 this
checkout is not the active root, 13 maintenance window paused or failed, 1 tool
failure. It never writes, never hashes whole packages (it checks the inventory
file hash) and is shipped inside installed packages like the other commands.
