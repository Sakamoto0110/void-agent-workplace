# Installation lifecycle

Contract IDs: `void.installation-pause/1`, `void.installation-update/1`,
`void.installation-relocation/1`, and `void.installation-removal/1`. The read-only verification is
[`void.installation-check/1`](installation-check.md).

These commands act on one registered installation: a project or workspace in
the infrastructure's local activation index. Inside a registered root, or below
it, a command acts on the installation that contains the current directory.
When roots are nested, the closest one wins. Elsewhere `-Id <id>` is required.
The commands never guess a target. Every response names the installation it
acted on.

Commands are verbs on the script itself. They run from the VAW source checkout
and from an installed adapter package. Exit codes are `0` done, `1` error, `2`
cancelled, `7` update not checked or check stale, `10` update available, and
`11` update or relocation blocked.

## Pause and resume

`vaw.ps1 pause` refuses new VAW operations that change anything for the
installation and for paths beneath it. Refused operations include managed
worktree operations, workspace deployment, controller handlers, project adapter
activation, update preparation and apply, baseline operations, campaign
execution, and version updates. Skills stay visible.

`vaw.ps1 pause -All` also hides the skills. The VAW skill catalog is empty, and
requests for individual skills fail with `skills_disabled`. Native skill links
of the installation are swapped to a package whose only skill explains how to
resume. A native skill link is a `.agents/skills` or `.claude/skills` junction
under the root or a workspace member whose target is a package under the
infrastructure's `.local`. The command reports any skill folder it cannot swap,
for example a plain directory, under `nativeExposure.unmanaged`.

`vaw.ps1 resume` undoes either level. It restores the swapped links to the
targets recorded at pause time, then permits operations and skill discovery.
Resume is never refused.

Read-only operations always work, including while fully paused. These are
status, `check`, `update -Check`, binding resolution, and `activation list` and
`resolve`. Skill listing also works at the first level. A pause does not stop
work already admitted, suspend agent processes, or enforce a filesystem
boundary. A client may keep instructions it cached before the pause.

## Update

An update moves a workspace installation to the platform version and the
definitions now in the source checkout, without uninstalling it.

`vaw.ps1 update -Check` is read-only. It compares the active selection with the
source version, the workplace definition and the profile revision. It reports
`up_to_date`, `update_available` (exit `10`) or `blocked` (exit `11`), with
`changes`, `blockers`, `warnings` and a `checkId`. The `checkId` is a digest of
the source head, the source tree's dirty state, the source version, the active
selection, and the profile and workplace definitions. Any change to these
inputs produces a new code. An update is blocked when the workplace definition
pins a different platform version than the source.

`vaw.ps1 update` prepares a new generation under
`.local/deployments/<id>-<version>-<head>` beside the active one. It changes
nothing that agents run. It rebuilds every selected package, qualifies them
against a rehearsal copy of the active registry that pins the new workplace
revision, and verifies the package inventory. It records `update.json` in the
generation. Pass the `checkId` from `update -Check` as `-CheckId`. Without a
current code, an interactive session asks for confirmation. A non-interactive
call is refused with `not_checked` or `check_stale` (exit `7`) unless
`-Unchecked` is passed. An unchecked preparation is recorded as such.

`vaw.ps1 update -Apply` switches to the newest prepared generation of the
installation. It refuses when the active selection changed since preparation
or the prepared inventory no longer matches. Under an update lock it does the
following:

1. Copies the selection, the registries and the maintenance window to a
   recovery directory.
2. Marks the window paused.
3. Pins the new workplace revision in the primary registries.
4. Replaces the selection atomically.
5. Moves the native skill links that point to a package of the same profile and
   agent.
6. Verifies the workplace binding with the new packages' own resolver.

On success the window is marked completed and the transition is recorded under
`.local/updates/<id>.json`. On any failure every control is restored from the
recovery copy and the command exits `1`.

`vaw.ps1 rollback` returns to the selection, registries, window and skill links
that the last apply replaced. It refuses when the controls changed since that
apply, and refuses a second rollback.

Updates are prepared from the source checkout. A workspace's own qualification
recipe, such as staged evidence scripts, is outside this contract. The low-level
`vaw.ps1 installation prepare-update -DestinationRoot <dir>` remains available
for workspace activators that need it.

## Relocate

An installation works only while two absolute references mirror each other.
VAW finds the installation through its activation index entry and, when it is
the selected installation, through `.local/installation.json`. The
installation finds VAW through its own activation record, which names
`infrastructureRoot`, its packages and its registries. `vaw.ps1 relocate`
moves the installation's folder and changes both directions together.

`vaw.ps1 relocate -To <folder>` is read-only. It reports the following:

- every index entry at or below the folder, including projects registered
  inside a workspace, and the selector;
- every string in those activation records that names the folder or a path
  below it;
- the location registries those records name in keys ending with
  `LocationsPath`;
- recorded paused skill links;
- skill links whose target is inside the folder;
- the Git worktree connections to repair.

Worktree connections cover worktrees of repositories in the folder or its
direct children, and linked worktrees up to three levels deep whose repository
is outside the folder. The report also lists blockers and warnings. Blockers
are an existing destination, a missing parent, another volume, a nested
destination, a reparse point, a deleted installation, a record that belongs to
another VAW, and a paused or failed maintenance window. Warnings include
selected package files that name the old folder.

`-Apply` requires `pause -All` on the installation and takes the update lock.
It records a journal with a copy of every control it will change under
`.local/relocations/<id>-<time>`. It then moves the folder with a single rename
on the same volume. It never copies. It rewrites the planned files and
repairs every worktree connection in both directions. Finally it verifies the
result:

- every moved index entry resolves to its record at the new path, and that
  record names the same VAW;
- each worktree reaches its repository;
- for a workspace with selected packages, the packages' own resolver binds the
  new folder.

A folder held open by another process is refused before anything changes. If
any later step fails, the files are restored from the journal, the folder is
moved back and the worktrees are repaired again. Paths outside the folder are
never rewritten. Evidence and receipts that name the old folder stay as
written. The journal maps the old folder to the new one.

Baseline stores named by a location registry keep immutable workspace
registrations, pinned by hash. Relocation never rewrites them. The preview
lists every registration whose root is inside the folder under
`baselineRegistrations`. After the move, register those workspaces again with
new IDs, retire the old registrations with the baseline `retire` command, and
sync the new ones.

`vaw.ps1 relocate -Undo` moves the installation back to where the last
relocation found it. It runs as a new relocation with the same checks. It
refuses to undo an undo. Resume the installation after either command.

## Uninstall

`vaw.ps1 uninstall` previews by default. It lists the package and registry
paths and the governance directory, without changes. During stabilization
the CLI refuses `-Apply`. Open **Installed** in VAW Setup and confirm the
current plan with **Uninstall**. It removes the activation locator and setup receipt, a matching
installation selector, the recorded adapter packages, and the installation's
binding entries in the primary registry and declared mirrors. Registry files
can serve other installations, so only owned entries are removed. The
`.governance` directory and authored files remain. A managed profile locator
is removed along with the installation records.

**Permanent uninstall** performs the same teardown and also removes the
entire `.governance` tree, including tracked files and any Git metadata inside
it. It also removes the installation's dedicated deployment generation when its
inventory proves exclusive ownership. On each attempt the operator must type
`PURGE <id>` and then the displayed absolute governance path. Product files
outside `.governance`, shared artifacts and Git remotes are out of scope.

Both forms require explicit consent to a fresh review, verify owned paths and
journal the planned teardown before the first removal. They refuse linked
paths. Permanent removal also checks the reviewed governance contents for
changes. After an interruption, review the same action again to finish the
same teardown. Uninstall keeps a local retirement marker
so that a later **Permanent uninstall** can find the target. That later run
removes the marker and the index entry.

### Workspace removal

The workspace is the unit of approval. Derive the affected projects from
verified membership and the activation index. Never discover removal targets
by scanning for nested directories named `.governance`. Show the owner and
each member's action, managed paths, retained registry mirrors and affected
skill links before accepting the workspace confirmation. Bind approval to
the member IDs and the full reviewed plan. Permanent removal requires the
owner's phrase and path once for the entire list.

Remove registered member installations before removing the workspace. A
member with only shared access loses that access. Preserve folders that
predate installation or lack proof of creation. A project created with a new
governance directory receives an origin identifier in the private index and
a matching `state/governance-origin.json` inside its governance folder. Only
a matching pair for the selected registration qualifies a nested folder for
permanent removal. Ordinary uninstall retains this proof so a later permanent
workspace removal can identify the same folders.

Recheck membership, content and owner restrictions under the activation lock.
Record the group journal before changing any member. Retry an interrupted
operation through the same workspace, with a fresh review. The final index
write retires or removes all affected registrations together. Filesystem work
is sequential and may be partially complete after an interruption.
