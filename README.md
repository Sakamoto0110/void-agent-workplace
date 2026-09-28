# Void Agent Workplace

Void Agent Workplace is a versioned, agent-neutral control plane for local AI
work. It binds a Git repository to a pinned project profile, composes shared
capabilities, and installs native Codex or Claude skills without placing agent
infrastructure in the target project.

NekoLib is one consumer of the platform. Generic behavior is validated against
a synthetic profile and does not depend on NekoLib names, paths, or policy.

The current canonical VAW version is `0.1.0.0`; its usual public projection is
`0.1.0`. Internal provenance always retains all four components.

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

- project binding and skill discovery;
- shared JSON Schema validation;
- versioned workflow state machines;
- cooperative pause and later resumption through validated checkpoints;
- campaign artifacts retained for inspection; planning, execution, and new
  campaign records are temporarily frozen by owner decision;
- reusable premise evaluation, freshness, and contradiction rules;
- contained paths, strict UTF-8 JSON, atomic local writes, and SHA-256 hashes;
- four-component internal product versioning with a three-component public
  projection;
- cross-agent read/write contracts; and
- staged, collision-safe packaging and platform validation.

The current topology deliberately does not implement a general template
system, forced-interruption recovery, agent-driven project creation, the future
`.docs/` versus `docs/` documentation split, or a universal code-writing
standard.

## Project families

The local, ignored `projects/` directory is the root of project families:

```text
projects/
|-- Neko/        managed projects; agents may control project contents
|-- Pixie/       managed projects; agents may control project contents
`-- Unmanaged/   hand-written projects; review and assistance by default
```

Each project beneath those families owns its own repository and version
history. Managed status concerns project contents only; remote creation, push,
publication, visibility, and external services still require their own
authority. See `docs/filesystem.md`.

## Binding and installation

Project identity comes from an explicitly configured Git remote. The
machine-local binding registry pins the remote identity to an exact profile
revision; resolution is local and never creates or changes a remote.

```powershell
.\scripts\register-project-binding.ps1 `
    -RepositoryPath C:\path\to\project `
    -RemoteName origin `
    -ProfileId nekolib `
    -ProfileRevision 6

.\scripts\resolve-project-binding.ps1 -RepositoryPath C:\path\to\project
```

Install a self-contained native package only into an explicit destination:

```powershell
.\scripts\install-profile-adapter.ps1 `
    -RepositoryPath C:\path\to\project `
    -Adapter codex `
    -DestinationRoot C:\path\to\isolated-skills
```

The package contains native global and project skills, exact capability and
contract metadata, schemas, runtime modules, lifecycle scripts, and a copy of
the pinned profile. It refuses destination collisions and does not install into
personal Codex or Claude roots by default.

## Repository layout

```text
contracts/       agent-neutral semantic and output contracts
schemas/         platform and durable-record JSON Schemas
capabilities/    versioned capability catalog and state machines
adapters/        authored native Codex and Claude skills
profiles/        project composition, routing, and native extensions
version.json     canonical four-component VAW product version
src/             deterministic PowerShell implementations
scripts/         user-facing lifecycle commands
tests/           generic synthetic and named-profile integration evidence
docs/            current human-readable architecture and history
projects/        ignored roots for independently versioned project families
```

Run the network-free platform checks with PowerShell 7:

```powershell
.\tests\Platform.Tests.ps1
.\tests\Versioning.Tests.ps1
.\tests\Filesystem.Tests.ps1
.\tests\Records.Tests.ps1
.\tests\Binding.Tests.ps1
.\tests\Adapter.Tests.ps1
.\tests\StateContinuity.Tests.ps1
.\tests\WorkflowPersistence.Tests.ps1
.\tests\CheckpointScope.Tests.ps1
.\tests\CampaignPremise.Tests.ps1
```

The NekoLib integration boundary remains separately testable:

```powershell
.\tests\DocumentationRecord.Tests.ps1 # Profile schemas; synthetic records, no NekoLib checkout
.\tests\NekoLibDecoupling.Tests.ps1 -RepositoryPath C:\path\to\NekoLib
```
