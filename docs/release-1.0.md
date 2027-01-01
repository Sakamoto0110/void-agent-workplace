# VAW 1.0.0 for Windows x64

This is the first stable release of Void Agent Workplace. The [1.x promise](versioning.md#the-1x-compatibility-promise)
applies to the documented stable interfaces and persistent formats. The
runtime and package manifests use the full version `1.0.0.0`. Bridge retains
its own protocol and version.

## Choose the right starting point

| Situation | Action |
| --- | --- |
| New installation | Verify the downloaded archive against its SHA-256 file. Extract into a new directory and open `Vaw.Setup.exe`. Keep the runtime, Support, Bridge and PowerShell directories together. |
| Existing installation | Retain the original reader, registration, profiles, adapter inventory, permissions and a verified offline backup of all stores. Identify the selected runtime before making a change. |
| Standalone project | With a matching, separately staged host at the registered path, use **Installations → Review update**. Check both adapters, exclusions and optional additions, then apply the reviewed selection. Run **Check** again. |
| Shared workspace | Leave its working reader in place. A 1.0 reader may inspect a selected 0.17 edition. It must refuse writes and skip older adapter execution. A writable switch needs an offline plan for that workspace. |
| Paused, mixed, unknown or retained installation | Keep the files and journal together. Follow [installation discovery](agent-transition.md#read-the-active-selection) and inspect the recorded reason before any write. |

On Windows, use PowerShell in the folder holding the archive and checksum.

```powershell
$archive = 'VAW-Setup-v1.0.0-win-x64.zip'
$expected = ((Get-Content -LiteralPath "$archive.sha256" -Raw).Trim() -split '\s+')[0]
if ($expected -notmatch '^[a-f0-9]{64}$' -or (Get-FileHash -LiteralPath $archive).Hash -ine $expected) {
    throw 'Stop. The archive does not match the expected SHA-256.'
}
```

Get the expected digest from a trusted release record. The hash checks the
archive bytes. It does not establish who produced the archive. The separate
[build procedure](../tools/README.md) also builds the deployment host.
An installation needs its own authorization before it can deploy a product.

Use the portable ZIP to install. Automatically generated source archives
omit historical installation plans, private maintenance inputs, the deployment
laboratory and the corresponding source inventory. A full private Git clone
retains those records and is required for source builds and qualification.
These exclusions do not sanitize Git history or change repository access.

## Upgrade and return limits

An update review covers the installed commands, the selected profile and
the sources used for the replacement packages. If these change, review the
plan again. Standalone updates build a separate edition and retain the
previous receipt. Keep both editions until recovery is verified. A project
with a custom native link requires a separate transition.

The [workspace adapter command](agent-transition.md#refresh-all-workspace-adapters)
requires the same platform version. General workspace switching, general
rollback and relocation remain suspended. Updating a Git checkout in place
can leave its selected workspace in inspection mode. Never edit a version,
activation or receipt to bypass a refusal.

For a supported return, keep writers stopped and verify the original reader,
the exact packages and the latest compatible data together. A restored old
database could discard work recorded since the switch. Preserve new writes,
including committed WAL transactions, and stop on any unreviewed difference.
The [recovery guide](stabilization-017.md#authority-and-recovery) identifies
the independent stores and controls.

## Repeat the private qualification

Use a clean clone on Windows x64 with Git, PowerShell 7, the supported .NET
SDK and Python 3.11 or newer. Supply the two intact, independently verified
portable packages. The previous package is the [RC2 checkpoint](release-candidate-2.md).
The test creates its own registrations and workspaces and accepts no
installation path. Use a new scratch directory for each independent run.

```powershell
python -B tests/Recovery/stable_upgrade.py $rc2 $stable
python -B apps/Vaw.Setup.Tests/update-smoke.py $stable
python -B apps/Vaw.Setup.Tests/native-client-smoke.py "$stable/bridge/Vaw.Bridge.exe"
./tests/RuntimePayload.Tests.ps1 -Fixture "$scratch/export"
./tests/Recovery/Generation.Tests.ps1 -Fixture "$scratch/inspection"
./tests/Recovery/Stabilization.Tests.ps1 -Fixture "$scratch/setup"
./tests/Recovery/MemberPolicy.Tests.ps1 -Fixture "$scratch/member" -RuntimeRoot "$stable/runtime"
./tests/WorkspaceAdapters.Tests.ps1
./tests/WorkspaceAdapters.Tests.ps1 -WithCleanup
```

The [cold rehearsal](../tests/Recovery/stable_upgrade.py) starts with real
0.17 packages, exercises the standalone Setup backend and stages a distinct
workspace binding and package inventory for 1.0. Each process interruption
has a known preimage. The test verifies new policy, project edits and
committed SQLite rows after returning to 0.17. It uses a separate SQLite
probe. The [Bridge and store tests](../apps/Vaw.Setup.Tests/README.md)
exercise actual Bridge records, access loss, backup and recovery separately.

The workspace exchange is test infrastructure. It assumes offline, trusted
inputs and no concurrent writers. It does not migrate a running machine,
certify power loss, upgrade native client registrations or replace a
production recovery procedure. See the [release criteria](VALIDATION_REQUIREMENTS.md#stable-package-transition).

## Known issue

Four of 40 bilingual search questions missed the expected heading in the
first five results during qualification. For registration IDs, shared test
files and bug ownership, use the [direct routes and reproduction steps](ISSUES.md#four-paraphrases-miss-their-expected-section).
A missing result cannot establish that a policy or earlier decision is absent.

## Stable scope

Use the standard Setup, Bridge, project and workspace tools within their
documented limits. The data laboratory and the execution controller remain
experimental. Do not infer search completeness from a successful exact
lookup or infer an active listener from a saved pairing. The [roadmap](ROADMAP.md)
records the disposition of each objective.
