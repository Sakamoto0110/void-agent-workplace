# Plan: move the Pixie workspace out of VAW

Status: accepted on 10 December 2026. The owner chose the target folder and the generic
`relocate` verb, which is implemented in VAW 0.15.0.0
([VAW-OPS-R009](../operations/tracking/installation-maintenance/ROADMAP.md#vaw-ops-r009)).
The live move of Pixie is pending.

## Goal

Move the Pixie workspace from `C:\Users\Nekovih\dev\VAW\projects\Pixie` to a folder
outside VAW without uninstalling it. The 0.15.0.0 installation, its selection and its
history stay intact.

The installation works only while two absolute references mirror each other:

- **VAW → workspace:** VAW finds the workspace through the activation index and the
  active-installation selector.
- **Workspace → VAW:** the workspace finds VAW through its selection record. That
  record holds `infrastructureRoot`, the packages and the registries.

A relocation must change both directions together, verify them, and be able to undo
them.

On 31 October 2026 the owner chose to move the repositories into VAW's `projects/`
folder (recorded in the `pixie-family-location` memory). On 10 December 2026 the owner decided the
workspace belongs outside VAW. Nothing between those dates records a move.

## Inventory (read on 10 December 2026)

### VAW → workspace (live controls that must change)

| Reference | Today |
|---|---|
| `.local/activations.json`, entry `pixie.activationPath` | `...\VAW\projects\Pixie\.governance\.local\activation.json` |
| `.local/installation.json`, `activationPath` | same |
| Git worktrees under `VAW\.local` | Their `.git` files point into the moved repositories' `.git\worktrees` folders: 10 for PixieEngine and 3 for PixieEditor. |

Registries (`.local/bindings/pixie.json`, `workplace-bindings.json` and the
`%LOCALAPPDATA%` mirror) bind by remote identity. They hold no paths and do not change.

About 1,000 files under `VAW\.local` name the old path. These are evidence, receipts
and logs, and they are **not rewritten**: they describe what happened at the time. The
relocation record maps the old root to the new one for anyone who reads them.

### Workspace → VAW (moves with the folder)

| Reference | Effect of the move |
|---|---|
| `.governance/.local/activation.json`, `workplacePath` | Must change to the new root. |
| `.governance/.local/activation.json`, `baseline.LocationsPath` | Must change. |
| `.governance/.local/activation.json`, `infrastructureRoot`, `packages`, `bindingsPath`, `registryMirrors` | Point into VAW. Unchanged. |
| `.local/vaw/baseline/locations.json` | Must change: `baseline-store` and the three `SDKs\public\...` entries. Entries pointing into VAW or `%LOCALAPPDATA%` stay as they are. |
| `.governance/vaw.ps1`, `Activate.ps1` | Resolve themselves through `$PSScriptRoot`. Unchanged. |
| Members' `.agents/skills` junctions | Their targets are absolute paths into VAW packages. The junctions move with the folder and stay valid. |
| Repositories' `.git/worktrees/*/gitdir` | Point to worktrees outside the folder: the VAW `.local` worktrees, `~\.codex\worktrees` and `dev\Pixie-VAW-Experiment`. Repaired with `git worktree repair`. |
| Worktrees inside the workspace: 4 for PixieEngine, 2 for PixieEditor, such as `PixieEditor\.local\worktrees\folder-browser` and `.local\vaw\baseline-050\editor` | Move with the folder. Repaired the same way. |
| Baseline output slots under `.local/vaw/baseline/outputs` | Build commands and `obj` files hold the old path. Baseline status may report them stale. A new propagation refreshes them. Old slots are kept. |

### Baseline registrations (found while implementing)

The workspace's baseline store, `.local/vaw/baseline/store`, holds 9 workspace
registrations whose `root` is inside the folder. Four are the live canonical consumers:
`pixie-editor-canonical`, `pixie-engine-canonical`, `pixie-inspector-canonical` and
`pixie-lib-canonical`. The other five are retained test workspaces: the
`independent-scenes-*` ones and `sdk-050-engine-producer`. Registrations are immutable,
and `output-layout.json` pins them by `registrationSha256`. The baseline also refuses to
register the same ID again with a different root.

`relocate` therefore never rewrites them. Its preview lists them under
`baselineRegistrations`. Propagation runs every `current` registration of a consumer,
and until now nothing could retire one. VAW now has a baseline `retire` command. For
Pixie, the step after the move is to register the four canonical consumers again under
new IDs at the new roots, retire the old ones, and sync the new ones. The five retained
registrations are retired too, because their roots moved.

### Outside both (follow-ups, not VAW controls)

- `~\.codex\config.toml`: 7 `[projects.'...\VAW\projects\Pixie...']` trust entries.
- Claude Code memory folders keyed by path, such as
  `C--Users-Nekovih-dev-VAW-projects-Pixie-*`. Copy them to the new keys so sessions keep
  their memory.
- Member documentation that reaches VAW by relative path, such as PixieEngine
  `docs/development.md` with `..\..\..\vaw.ps1`. Three or four Markdown files per
  repository. These are product commits in each repository.
- Leave `dev\Pixie-VAW-Experiment`, a sandbox from 6 November 2026, unchanged.
- Leave `dev\PixieEngine`, the leftover from the 31 October move with an empty `.git`,
  unchanged. Deleting it is the owner's decision.

### What blocks the move today

1. `Activate.ps1 -Relocate` refuses a deployed workspace. It answers: "Use the
   qualified installation procedure for a deployed workspace." No such procedure
   exists, so VAW has no way to keep the two directions mirrored for a qualified
   installation.
2. The workplace definition's `baseline/prepare.ps1` derives the workspace as
   `Join-Path $VawRoot 'projects/Pixie'`. After the move, baseline preparation would
   act on a missing folder.
3. A folder that a process holds open cannot be renamed. Every Claude, Codex, Visual
   Studio or terminal session with its working directory inside the workspace must be
   closed first, including this one.

## Design

### VAW: `vaw.ps1 relocate` (new verb, contract `void.installation-relocation/1`)

```powershell
./vaw.ps1 relocate -Id pixie -To C:\Users\Nekovih\dev\PixieEngineWorkspace           # preview
./vaw.ps1 relocate -Id pixie -To C:\Users\Nekovih\dev\PixieEngineWorkspace -Apply    # move and rewrite
./vaw.ps1 relocate -Id pixie -Undo                                     # move back and restore
```

- **Preview** (default) is read-only. It lists every live reference in both directions
  and what it will become. It also lists the git worktrees to repair, the historical
  files left unchanged, and blockers: the target exists, the target is on another
  volume, open handles, paused-maintenance state, or a reparse point on either path.
- **Apply**
  1. Requires `pause -All` on the installation, so no agent works during the move.
  2. Takes the update lock.
  3. Writes a relocation journal under `VAW\.local\relocations\<id>-<ts>\` with copies
     of every control it will touch.
  4. Moves the folder with a single `[IO.Directory]::Move`. That is an atomic rename on
     one volume, with no copy fallback.
  5. Rewrites the record's `workplacePath` and `baseline.LocationsPath`, the baseline
     `locations.json` entries under the old root, the index entry and the selector.
     Every write is atomic and mirrored.
  6. Runs `git worktree repair` from each moved repository, passing every recorded
     external worktree.
  7. Verifies, without the resume: `installation status`, `check`, the governance
     launcher's `resolve-workplace-binding`, the installed `skills list` per member,
     and that each reference resolves in both directions (index → record → index).
  8. If anything fails, it moves the folder back and restores every control from the
     journal.
- **Undo** reverses the last successful relocation while the journal still matches.
- **Generic:** this works for any registered project or workspace, not only Pixie. For
  a locator-only project, the existing `-Relocate` path is enough.

### Pixie: workplace definition revision 17

`baseline/prepare.ps1` takes the workspace root from the selection's `workplacePath`
(or a parameter) instead of `VawRoot + 'projects/Pixie'`. `FILESYSTEM.md` states the
layout relative to the workspace root. This goes in as an ordinary `update` (check,
prepare, apply) **before** the move, while everything is in a known-good state.

## Sequence

1. VAW: implement `relocate` with tests on synthetic roots. The tests cover the
   preview, the apply with a nested git worktree and an external worktree, a failure
   that restores everything, undo, and refusal on an open handle or another volume.
   Commit on a branch and merge.
2. Pixie: definition revision 17. Then `update -Check`, `update` and `update -Apply`,
   and verify.
3. Close the sessions and IDEs that hold the workspace open.
4. `pause -All -Id pixie`.
5. `relocate -Id pixie -To <target>` (preview, reviewed), then `-Apply`.
6. Register the four canonical baseline consumers again under new IDs at the new roots,
   retire the old registrations (baseline `retire`, added for this), and sync the new
   ones. The propagation plan addresses consumers, not workspace IDs, so it does not
   change.
7. `resume -Id pixie`. Then `check`, baseline status, and a baseline propagation if the
   slots are stale.
8. Follow-ups: Codex trust entries, Claude memory folders, member documentation commits.

## Decided

- Target folder (owner, 10 December 2026): `C:\Users\Nekovih\dev\PixieEngineWorkspace`.
  The name says it is a workspace, not a project. It is free, on the same volume
  as VAW, and has no reparse points. The activation ID stays `pixie`; the relocation
  keeps the registered ID instead of deriving one from the folder name.

- Generic `vaw.ps1 relocate` verb, not a script for Pixie only (owner, 10 December 2026).
- Version: kept at 0.15.0.0, like the rest of the 0.15 installation commands. The owner
  can still choose 0.16.0.0.
