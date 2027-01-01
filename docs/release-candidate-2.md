# VAW 1.0 RC2

RC2 is the second private stabilization checkpoint for Void Agent Workplace
on Windows x64. It keeps the [runtime version](../version.json) at
`0.17.0.0`, as RC1 did. The milestone name identifies a Git revision.
Consumers continue to resolve the platform version and exact package
inventory already recorded for their installation.

The [qualification record](VALIDATIONS.md#rc2-installation-and-recovery)
identifies the tested code, environment, initial build and recovery results.

## What changed since RC1

- Workspaces and standalone projects can own their Bridge conversations
  and searchable documentation in [local stores](../tools/databases/README.md).
  Operators can back up and restore one owner independently.
- [Artifact registration](workspace-cleanup.md) records a recipe before
  generation. An authorized producer can release one verified intermediate.
  The general deletion sweep remains retired.
- [Workspace composition](../contracts/binding/workspace-composition.md)
  preserves independent repositories and supports a portable root. An
  approved document set can be indexed from a reviewed commit while local
  edits stay outside that index.
- The [Windows package](../tools/README.md) exports runtime files from the
  selected Git commit and creates generic protection markers. Installation
  records, local approvals, historical relocation plans and private profiles
  remain outside the runtime export.

## Compatibility rehearsal

The transition exercise runs on synthetic registrations. Keep the original
runtime, registry, database set, package inventory and activation together.
Never change a live version file to simulate an upgrade.

| Host | Selected generation | Supported behavior |
| --- | --- | --- |
| Same as selection | Same as host | Existing checks and owner permissions apply |
| 0.17.0.0 | 0.16.0.0 | Inspect the previous generation |
| 1.0.0.0 test host | 0.17.0.0 | Inspect the previous generation |
| Any other mismatch | Any | Stop and review the selection |

In inspection mode the CLI reports attention, verifies the workspace file
inventory or the standalone adapter receipt, and skips adapter execution.
Setup refuses changes. The instance commands refuse both offline maintenance
and online indexing. Restoring the original reader requires no pin changes.
The older 0.17 to 0.16 return procedure remains specific to that pair.

## Reproduce the checks

Use a clean Git clone of the `v1.0-rc2` tag with no installations. The
[stable rehearsal](release-1.0.md#repeat-the-private-qualification) uses
both packaged readers. From PowerShell 7 on Windows,
choose a fresh temporary test root and run the following commands. The build
installs tools only in the test clone. Each test creates its own inputs.

```powershell
$fixture = [IO.Directory]::CreateTempSubdirectory('vaw-rc2-').FullName
./tests/RuntimePayload.Tests.ps1 -Fixture "$fixture/inputs"
./tests/Recovery/Generation.Tests.ps1 -Fixture "$fixture/generations"
./tests/Recovery/Stabilization.Tests.ps1 -Fixture "$fixture/setup" -InspectNextHost
python -B tests/Recovery/test_storage_transition.py
python -B tests/Recovery/test_native_return.py
python -B tests/bridge-migration.py
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ./tools/Build.ps1
./tools/databases/Build.ps1
./tests/DatabaseRouting.Tests.ps1
./tests/InstanceScripts.Tests.ps1
./tests/ProjectDocumentEnrollment.Tests.ps1
./tests/WorkspaceDocumentEnrollment.Tests.ps1
./tests/DocumentationFoundation.Tests.ps1 -InstanceCli "$PWD/apps/Vaw.Instances/bin/cli/Vaw.Instances.exe"
```

For the [native maintenance test](../tests/Recovery/BridgeMaintenance.Tests.ps1),
build the Setup and Bridge projects in Release configuration in separate
output directories. Supply the loose Setup assembly, the Bridge executable
and a new fixture directory for each run. Run once with
`-RuntimeVersion 0.17.0.0` and once with `-RuntimeVersion 1.0.0.0`.
Both runs use the same
candidate binaries and synthetic runtime descriptors.

## Boundary of the milestone

The [roadmap](ROADMAP.md#rc2-scope) lists the evidence and limits for the
seven active objectives. The data laboratory and independently unqualified
[execution controller](controller-qualification.md) remain experimental.
Existing holds, owner decisions and deployment approval requirements remain
in force.

The stable [compatibility commitment](versioning.md#classification) and a
write-enabled upgrade of an existing installation require separate decisions
and validation. Before public distribution, review the complete Git history,
all visible branches and release assets for private records, choose licensing
terms and qualify the exact distribution. The repository stays private.
