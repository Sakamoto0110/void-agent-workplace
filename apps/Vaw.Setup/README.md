# VAW Control Center

Control Center opens on **Installations**. Choose **Setup** to configure an installation, **MCP** for Bridge access or **Activity** for recent operations.
On a narrow window, switch between **Directory** and **Details** to see the
selected installation. On a short window, open **More** at the bottom of the
sidebar to find **Administration** and **Runtime settings**.

Open `Vaw.Setup.exe` from the extracted portable package. The package includes
VAW, the bridge and PowerShell 7.6.9. Git for Windows must be available on
`PATH`. Keep the runtime at a stable location after registering installations.

The portable build bundles the managed and native libraries into two compressed
executables, one for Setup and one for the Bridge server launched by MCP clients.
Manage the Bridge from Control Center. Both tools ship together. Keep
`Support`, `runtime`, `powershell` and `bridge` beside Setup. PowerShell retains
its own dependencies. Run `Vaw.Setup.exe --verify-package` to check WPF, SQLite
and required companion files without opening the UI or connecting a client.

For direct access from a source checkout, [build the installed tools](../../tools/README.md)
and open `tools/Vaw.Setup.exe`. Rerun `tools/Build.ps1` to update the
installation. The desktop copy is independent of shortcuts and build output.

For deployment, select the source checkout in **Runtime settings** and use
`tools/powershell/pwsh.exe` or PowerShell 7.5 or later from Program Files.
The panel and host check the path and the bundled PowerShell 7.6.9 executable
digest. When updating the bundle, review the new hash in
[InstalledSetupShell.cs](../Vaw.Deployment/Hosting/InstalledSetupShell.cs).
Use `tools/bridge/Vaw.Bridge.exe` for local client registrations.

Use **Runtime settings** to select an existing VAW root or another PowerShell
7.5+ executable. The installation list caches its last verified results when the
runtime is unavailable. The installation index and receipts remain in VAW.
Set `VAW_SETUP_SETTINGS_DIR` to an absolute directory when running with
isolated desktop preferences or a disposable validation profile.

## Build

The executable and its windows use the shared vD-Resources app icon
(`neko-purple-light`).

Use [`tools/Build.ps1`](../../tools/Build.ps1) to install all three tools
in a clone. The separate command below produces a portable Setup and Bridge
archive. It requires a Git checkout with clean runtime sources, the .NET 10
SDK and PowerShell 7. The package selects committed runtime inputs and the
two generic profile templates. It creates its own protection markers.
Local policies, relocation records and private workplace definitions stay
with the original installation.

```powershell
pwsh -ExecutionPolicy Bypass -File ./apps/Publish-VawSetup.ps1 -Zip
```

The default staging directory is `apps/Vaw.Setup/bin/publish/VAW-Setup-<timestamp>/`.
Install the verified package in `tools/` before registering clients. Build cleanup
may remove the staging directory.
The script verifies the version-specific PowerShell archive against the checksum
from [the PowerShell release](https://github.com/PowerShell/PowerShell/releases/tag/v7.6.9).
It accepts a previously downloaded copy with `-PowerShellArchive`. The output is
a standalone Windows x64 folder with an optional ZIP. Worktree closure is
permanently retired. The legacy deployment route stays frozen. The portable
package carries no private owner approval for `deployment/1`.

The SDK can also produce a framework-dependent build under
`bin/Release/net10.0-windows/` and a self-contained build under its `win-x64/`
subdirectory. The latter includes the .NET runtime and language resources.
Keep the published package in `tools/`. Local `bin/` and `obj/` folders can
be regenerated after tests that load build assemblies have finished.

## Manage installations

**Setup** accepts a repository root or a parent workspace folder. You can
initialize an empty repository, including one without a remote or first commit,
and install the local profile. **Discover** shows the resolved profile and
planned skills grouped by adapter. **Review installation** shows the exact
capabilities, package destinations, skills and replacement intent.
**Apply installation** writes the reviewed configuration.

New unbound local repositories use the `managed-project` profile in Setup.
It offers 23 eligible capabilities and 12 skills per adapter in this release.
Existing local bindings, explicit profiles and governed workspaces retain their
own choices and revisions. The CLI keeps its original local profile default.
An older runtime may require switching to the updated source or bundled
runtime in **Runtime settings**. Each runtime has its own installation index.

Use **Choose capabilities** or **Choose skills** after discovery. **Select all
eligible** restores the initial selection. **Clear optional selection** keeps
the project binder and skill discovery. Native skills that cover more than one
capability show their dependencies and keep them together. Removing a native
skill only removes its capabilities from that adapter. A project-specific
skill can be omitted independently. Review the actual skills for each adapter
before applying. Installed adapters stay selected to retain ownership records.

Open **View details** to inspect how the profile affects catalog availability or
change the adapters, capabilities or skills. Eligible choices start enabled on
new projects. Discover preserves choices you disable for the current project.
**Paths and binding** inside **View details** contains the activation ID,
profile, binding and package settings. When a remote needs a profile selection,
choose an approved profile or select **Use local profile**. Default packages
stay in the project's VAW-managed artifacts. Package settings can direct them to
existing ignored native skill directories using VAW's usual destination checks.

A workspace is a container for member repositories. Register the workspace and
configure its selected member repositories. Governed workspace selections are
observed through their declared VAW definitions and existing activations.
Deployment transitions follow the owner-approved procedure. Workspace and standalone
project registrations retain separate installation identities and removal plans.

**Administration** opens the administration panel with the current selection.
Expand a workspace to select an individual project. Search checks names,
profiles and status first, then falls back to paths. A matching member keeps
its workspace visible. Press Escape to leave the Installations selection unchanged.

Choose **Policies** to manage project restrictions or **Configuration** to
review the installed choices. **Activity** opens the history for the selected
path. Workspace-managed profiles show who controls them. In inspection mode
the panel keeps profile editing disabled.

Choose **Deployments** at the top of the main window, then choose a workspace or
standalone project. The menu lists each owner once. **Installations → Deployments**
and **Administration → Deployments** open the same panel for the selected installation.
Opening the panel reads the journal and checks the active GitHub CLI account
on github.com. Each deployment operation requires review. Use **Check sign-in**
after switching accounts. Automatic journal refreshes only read local records.
If GitHub CLI is missing, install it in its standard Windows Program Files location.
When signed out, choose **Sign in with browser** and follow the prompts in the
GitHub CLI window, or run `gh auth login --hostname github.com --web` in a terminal.
Setup verifies the account after the CLI window closes. The
[GitHub CLI sign-in flow](https://cli.github.com/manual/gh_auth_login) manages
credentials. Signing in grants no deployment authority.

Choose **Deploy** to review the active installation's configured request.
Workspace members open their owner's complete plan. Check the account, versions,
repositories, source and base commits, workflow pins and plan SHA-256. **Back**
discards the review. The owner can approve this exact operation and start it,
or start a previously approved plan while its single-use decision remains valid.
Setup checks the selected source runtime, host and decision again before starting.
Inspection-only installations and held or stale bindings cannot dispatch.

Keep the window open during execution. Setup reads the local journal once a
minute without disabling controls. Turn off **Auto-refresh (1 min)** to update
the view manually with **Refresh**. Setup remembers the preference. The host
continues monitoring GitHub either way. **Build & CI** shows checks and package
evidence. **Releases** lists receipts and **History** shows recorded transitions.
At **BUILD PENDING**, seal the exact integrated packages before selecting
**Resume**. At **AWAITING APPROVAL**, review the integrated snapshot and its
artifact hashes before approving publication. Retry, abort, resume and rollback
each require a fresh review of the selected journal revision. Check the latest
records after an interruption. Only **COMPLETED** confirms delivery.

Choose **Edit profile** to review skills for each adapter. For a standalone project,
Setup can add supported capabilities to a narrow profile. The review lists
the additions before Apply. Existing selections are preserved. The two
built-in templates stay unchanged. Governed workspaces retain their own
configuration procedure.

A registered project has a local `.governance/profile.json` with the registration
ID, profile ID and absolute VAW infrastructure root. The definition lives in
`profiles/<profileId>/profile.json` under that runtime. Git ignores the locator
and private definitions. The portable build includes only the two templates.
Existing adapter bindings, including older template IDs, keep their revisions.
Uninstall removes the matching locator and preserves the private definition.

**Installations** groups projects under their verified workspaces. Click a workspace
or use the arrow keys to expand or collapse it. A filter keeps the parent of
a matching project visible. A registered project with workspace packages
appears once. A member without a separate registration still has its own view.
Select a member and open **Project policies & skills** to restrict capability
selection or hide individual skills per adapter. An older runtime opens for
inspection. Changes require a compatible runtime and package generation.
**Review configuration** shows workspace member paths, profiles and adapters.
**Pause** stops managed work while retaining skill discovery. **Hide skills**
suppresses discovery without pausing. **Disable** combines pause and hidden
skills. **Resume** restores local access subject to inherited restrictions.
In **Installations**, select an installation to review its removal. **Uninstall** keeps the
`.governance` folder and removes managed registration files and packages.
**Permanent uninstall** also removes the entire folder, including tracked files.
**VAW cannot undo this deletion.**
Both buttons open a read-only review of managed files, packages and registry
entries. Cancel is the default. Confirm **Uninstall** to proceed. For permanent
removal, type `PURGE <id>` and the exact absolute folder path shown, then click
**Permanent uninstall**. A changed plan requires another review. The CLI remains
preview-only. An inspection-only runtime cannot perform either operation.
Git inventory and artifact plans are read-only.
Worktrees and branches are displayed in report mode.

### Inspect artifact retention

Open **Installations** → **Artifact report** and choose the owner's existing
cleanup settings. The report covers all listed projects. Projects with budget
alerts appear first. Select a project, task, campaign or agent to compare its
items by logical size. Select an item to see its active consumers, dependencies,
retention reasons and any time-limited keep. Closed items await manual review.
No timer or report releases an artifact.

Reclaimable size estimates the space released if the item were removed,
including items currently protected. A successful finish preview grants no
permission to delete. **JSON** shows the complete plan, including missing roots
and unregistered content. Older plans open directly as JSON. Use the
[build artifact workflow](../../docs/workspace-cleanup.md#build-and-publish-intermediates)
to register a recipe and finish one validated output.

### Uninstall a workspace

Open **Installations**, select the workspace and review its project list. Confirm
the workspace once for the whole list. **Permanent uninstall** asks for
`PURGE <workspace-id>` and the workspace's absolute `.governance` path.
You never need to type the member paths. Cancelling leaves the group intact.

| Target in the review | Uninstall | Permanent uninstall |
| --- | --- | --- |
| Workspace | Keep its governance folder | Delete its entire governance folder |
| Registered project with verified VAW-created governance | Uninstall and keep the folder | Uninstall and delete the entire folder, including files added later |
| Registered project with pre-existing or unverified governance | Remove the VAW installation and keep the folder | Remove the VAW installation and keep the folder |
| Member with workspace access only | End workspace access | End workspace access |

**Folder deletion is irreversible.** Check every affected path before
confirming. A missing origin record on an older installation means VAW
keeps that project's folder. Unrelated repositories stay outside the review.
If VAW cannot read a protected file to verify its contents, permanent removal
stops. Choose **Uninstall** to keep the folders and their protections.
If membership, protection or reviewed contents change, review the updated
plan. After an interruption, resume from the workspace using the same action.

### Inspect a failed check

When **Check** reports a broken installation, its row changes to **Broken**.
The details show the failing components, version, path and profile. **View
error log** reopens the failure details saved by Setup. **Check again** runs
a fresh read-only check. Neither action repairs or reactivates the project.
The local Setup settings retain the last failure across restarts for the same
installation and version. Checks made by older builds did not store this log.

### Review an installation update

For an older installation, **Installations → Review update** compares the installed
version with the selected VAW runtime. Review new, removed and changed capabilities.
Eligible additions start checked. Clear any optional ones you do not want and
choose **Review choices** to recalculate the plan. **Apply update** uses only
the reviewed selection. Changing an installed adapter file, the selected
profile or the runtime sources invalidates the review, even if the version
and the list of skills look the same. Review again after any such change.
The comparison detects changes since the review. Use a trusted distribution
and check its digest separately before starting.

A verified standalone project can replace its adapters when the only failed
check is an older adapter version. Setup validates new packages in separate
folders before switching the setup receipt. The previous packages stay in
place and the new edition retains the previous receipt. A missing project
identity, legacy storage, a protected installation or another failed check
prevents the update.

For a workspace with a shared adapter selection, **Installations → Check adapters**
compares the installed and source revisions even when the VAW versions match.
This read-only review shows any blockers and a PowerShell 7 command for the
selected workspace. Use the source CLI's `update -AdaptersOnly` flow to review
and apply an exact plan for both agents across all members. General generation
switching remains suspended. Setup cannot apply workspace updates or update
a single member independently.

In **Installations**, **Review configuration** reads the current package selections
and restrictions for the project or workspace members. A selected item can still
be frozen or blocked. Use **Edit project configuration** to start an editable
draft from an installed project's saved package selection. Review the changes and
use **Apply installation** to replace its packages.

## Set policies

Choose **Installations → Policies** for a project or workspace. The checkboxes
set local restrictions. Inherited rules are listed separately. Workspace rules
also apply to contained repositories. Policy updates use the installation index
lock and reject stale edits. Restrictions can prevent package replacement,
block a client adapter, protect uninstall and governance removal, or exclude
capabilities from new packages. Managed read-only mode blocks installation,
removal and operations that use the VAW activation work guard. Pause, resume
and policy administration remain available.

A policy changes future VAW operations. Existing packages and running clients
keep their code until explicitly updated. Use **Edit project configuration**
to review and replace standalone packages. Use the MCP controls separately
for conversation access. These controls do not impose OS filesystem permissions.

## Follow operations

**Activity** shows the latest 250 matching operations in the selected runtime.
It refreshes every two seconds while Live is enabled, including during an
installation. The per-user journal starts on first launch. Setup, updated
`vaw.ps1` and `Activate.ps1` commands and saved workflow transitions emit
metadata. Older installed scripts must be updated to emit their own events.
The journal contains local paths, names, times and outcomes. It omits command
lines, approval text, workflow reasons, invitations and chat content.
It reads the last MiB of each of the seven latest daily files in
`%LOCALAPPDATA%/VAW/Setup/activity` or the configured settings directory.
Old files remain local until removed. Other desktop applications and agent
reasoning are outside this log.

## Monitor MCP

The MCP Bridge is stable for the RC1 workflows. A successful tool check
confirms discovery. Use **Diagnostics** to confirm that each chat received
and answered a message. Managed installations store conversations in
[each workspace or standalone project](../../docs/ROADMAP.md#bridge-storage).
The runtime stores routing information and administrative events.

**MCP** shows installation access switches, an independent server check
and local client registration controls. Access can be turned off without
uninstalling VAW. **Verify MCP tools** starts a short-lived test server.
The check verifies the negotiated protocol, local Bridge version, names and
input schemas for both roles. A running client can still have an earlier
server in memory. Reload the MCP integration or restart the client after an
update. Codex and Claude Code own their active stdio server processes. Registration
removal requires confirmation and a matching executable, role and runtime.
The panel also recognizes an earlier portable launcher under the same
runtime's `tools/vaw/windows-x64/VAW-Setup-*/bridge` directory and its legacy equivalent.
The removal prompt shows the exact launcher and runtime. A different
registration with the same name stays protected. A client restart may
be necessary after registration changes. Claude Desktop manages its extension.
Codex may record approval preferences for specific Bridge tools. Setup checks
the effective preferences against the user registration and keeps them intact
when reading status or opening chats. Removing the registration also removes
its preferences. If they change after review, refresh before removing it.

## Pair Codex and Claude

Start with **MCP → New paired chats** to create a pair, or use **Pairings
and traffic** for conversations that are already open. The
**Bridge** menu appears at the top of the main window once Codex or Claude has
joined an enabled pairing. It lists each linked installation once. The link
remains available when the chat closes. Ending the last pairing or disabling
access hides the shortcut. An unused invitation alone leaves it hidden.

**Installations → Bridge** opens the same window for a linked project or its
workspace. In a workspace, check the repositories for one invitation or
choose **Select all**. Each chat uses its own checkout of any selected
repository. For example, Codex can work in the engine and Claude in the
editor while sharing a single conversation and history. **Repository
permissions** controls access independently of the selection.

### Resume or end a conversation

Agent actions appear automatically in an open Setup. The main menu and MCP
cards check the pairing database every two seconds. The open Bridge checks
the pair list, listener state and diagnostics every four seconds. These are
polling intervals, so a slow access check can delay an update. For multiple
pairs, the card counts conversations once even when they share several
repositories. Open **Pairings and traffic** for the individual participants.
An older server can record joins but does not report an active wait.

The **Pairings** list stays visible above every tab, including **New chats**.
Select the saved pair to see the actual shared repositories, starting checkouts
and the two participant states. A title identifies a VAW-created pair. Two
pairs can have the same title, so compare the short ID as well. Client sidebar
groups and Claude environments remain independent of the authorized Git roots.

Click **Status**, **Projects** or **ID** to sort. Click the same header again
to reverse the order. Use Ctrl+click to toggle rows, Shift+click for a range
or Ctrl+A to select all. Drag across rows to draw a selection rectangle.
Hold Ctrl to toggle the rows inside it. Escape cancels a drag.

The pairing toolbar shows only **Refresh** for mixed statuses. With matching
statuses, confirm the action once for the selection. Setup processes one pairing
at a time in display order, checks each identity and status again, and reports
skipped or failed IDs. The list keeps closed pairings selected so you can
review and remove them together. Removal keeps the original chats and records
the action in **History**. Batch pings queue one request per pairing for Claude
without sending desktop prompts.

| State | Next step |
| --- | --- |
| Starting chats | Wait for both initial joins and the launch confirmation. Messages are blocked until then. |
| Not joined | Use the same invitation before it expires. A manual invitation lasts 15 minutes. |
| ○ Paired only | The identity is saved. Setup observed no active wait for this side. Open the chat and ask it to listen when needed. |
| ● Listening | The chat was waiting for Bridge traffic at the time shown under Pairings. A lost process can leave this indicator visible for up to six seconds, plus the panel refresh interval. |
| Access blocked | Check the installation, selected member permissions and owner policy. **Refresh** forces a new check. |
| Invitation expired | Close the incomplete row and issue a fresh invitation. A completed join survives expiry. |
| Closed | The connection has ended for both participants. Use a new invitation to pair again. |

**New chats → Reopen chats** is available for a valid pair that Setup created.
It checks the saved identities, checkouts, client registrations and current
permissions, then opens the original sessions. A manual invitation does not
record two desktop launch destinations. Reopen such chats in their clients.
In either case, reconnect with the original chat UUID and checkout and omit
the code. Ask the receiving chat to listen. No background agent is started.

An idle timeout, client exit, delayed approval or canceled wait ends that wait.
Explicit **End pairing** or `bridge_leave` closes the pairing for both sides.
After a lost response, retry the same request UUID with exactly the same
message. If both sides ask at once, reply to the incoming request, then resume
`bridge_wait` with the original outgoing UUID. A client may require a separate
approval for these operations even if local filesystem access is unrestricted.

### Start two new chats

Drag the lower-right grip below **Pairings** to change the list
height. A separate grip below the project lists in **New chats** resizes
both columns together. Double-click a grip to fit the list to its contents.
With the grip focused, use the arrow keys to resize it or Enter to fit.

1. In **MCP**, enable Bridge for the installation and choose **New paired
   chats**. A linked installation also offers **Bridge → New chats**.
2. Choose how the chats should start.
   - For a complete workspace, select **Start both chats in the workspace
     root**. In Claude Desktop, open a blank **Code** session in **Local**
     mode and leave the message box empty. Check the workspace path and
     **All projects** list in Setup.
     Files elsewhere in the workspace can also be visible to both clients.
     If any member is unavailable or blocked, Setup cannot start this way.
   - To start in a member repository, leave that option off and choose a
     **Starting folder** by project ID. **Start Claude elsewhere** lets the chats use different
     working directories. **Include more folders in both chats** adds
     other members. Check **Folders for both chats** before proceeding.
     Both starting folders are required.
3. Optionally enter a shared **Chat name**. The default uses the workspace
   folder name or the selected project IDs. Choose **Create and open both chats**
   once. A successful launch uses one model turn per client and the current
   history settings in Connection. Choose trusted folders only. Clients can
   load project instructions and hooks under your account.

For a workspace start, Setup selects a saved **Local** environment in Claude
Desktop or tries to create and select one. The starting folder must be the
workspace root. Every member repository must appear once as an additional
folder, even if it sits inside the root. For four projects, that means one
root and four additional folders. Use each repository's current branch and
turn off worktrees. Setup rejects extra folders and stops if a name conflicts
or the match is ambiguous. It never overwrites a saved environment or
substitutes a root-only session.

If Setup cannot confirm the environment through Claude Desktop, the
**Claude Desktop environment** dialog lists the exact paths. In Claude Desktop,
create and save the **Local** environment if needed. Select it and leave
the Code message box empty. Choose **Yes** in Setup
to recheck the environment before issuing an invitation or starting Codex.
**Cancel** stops the launch before either chat is created.

This requires signed-in local Codex and Claude Code CLIs, both desktop apps
and the VAW Bridge user registrations in **MCP clients**. Setup checks both
CLI sessions before issuing an invitation. If needed, run `claude auth login`
or `codex login` in a terminal and complete the browser sign-in. Setup uses
the [Codex app server](https://developers.openai.com/codex/app-server/).
Workspace starts use Claude Desktop directly. Project and member starts
use the [Claude Code CLI](https://code.claude.com/docs/en/cli-reference).
The invitation is visible in both client histories, even when Bridge
message retention is off.
The create action authorizes the initial Bridge connection. If Codex requests
approval, Setup matches the exact tool, arguments, thread and turn and grants
it once without saving an approval rule.
Setup verifies the session UUIDs, actual Bridge joins and checkout paths
before retiring the invitation. It saves the title and launch locations
with the pair in the local Bridge database. Manual invitations are independent.

The parent folder can be outside Git. For a workspace start, the Bridge
validates each member and uses the first registered member in project ID
order as the Git checkout for both connections. This checkout identifies
the connection when reconnecting. The **Pairings** panel shows the starting
folder and its tooltip identifies the checkout. Reopening verifies that
the workspace still has the same repository set. Older pairs keep their
original starting directories.

The pairing scope, the two working directories and each app's sidebar are
separate. Setup supplies the selected folders as Codex runtime workspace
roots. It checks both the creation response and the saved thread. It assigns
an existing app-server project only for a unique match by path. Starting at
the workspace root favors the project containing just that parent folder.
Starting in a repository favors an exact match for the selected folders.
The parent project is eligible only for a complete workspace. The desktop sidebar can have a
different project catalog, so an ungrouped chat may still have all folders.
Setup never changes a shared project or environment to force a match.

Canceling or failing during setup revokes the new invitation and leaves other
pairings intact. If you cancel during creation, Setup asks Codex to delete only
the new, unconfirmed thread identified by this attempt's start receipt. It
reports an unconfirmed deletion. A Claude chat or a chat from a failed or
timed-out launch can remain in history. After both
joins are confirmed, a desktop handoff failure leaves the pair available
for reopening.

### Check Claude folders

After creation or **Reopen chats**, expand **Claude folders** in **New chats**.
The report shows each repository separately from the result of opening the
chats. It distinguishes the starting folder, repositories under that folder,
explicitly added folders and missing folders. If Setup cannot verify the
session metadata, the report says so.

To check again, select a pair created by Setup and choose **Check folders**.
This reads the saved Claude Desktop session without opening either chat,
changing permissions, starting listeners or sending prompts.

For new workspace launches, Setup checks the session's original environment ID
and compares the listed and added folders against all member paths.
A folder request or a nested path alone does not count
as an explicit entry. Older pairs retain their original launch settings.

Project and member launches pass additional folders through
[`--add-dir`](https://code.claude.com/docs/en/cli-reference#cli-flags).
On this path, Setup can add missing folders outside Claude's starting
folder during creation or reopening, including folders removed manually.
It uses the session's [Add folder](https://code.claude.com/docs/en/desktop#add-folders-to-a-session)
picker and leaves saved environments and unexpected folders unchanged.
Keep the session visible and the composer empty. Review any trust prompts.
The picker supports English and Brazilian Portuguese on Windows.

**Reopen chats** requests the saved [Codex thread](https://developers.openai.com/codex/app/commands)
and [Claude Desktop session](https://code.claude.com/docs/en/desktop#coming-from-the-cli)
by UUID without creating a pair, sending a prompt or changing Codex roots.

### Link existing conversations

Select the invitation repositories and choose **Find open Claude chats**.
Setup shows unpaired Claude Code conversations whose verified starting folder
and additional folders belong to that selection. A chat at the workspace root
requires the full set of registered repositories. Changing the selection clears
the results. Use **Manual pairing** for chats without verifiable local folders.

Select a destination explicitly, even if there is only one result. Choose
**Link and test selected chat** to send an invitation and an ACK request.
The chat needs the VAW Bridge MCP tools and an empty composer. Setup checks
the conversation, folders and pairing again before sending.

**Send ping** queues another test for the selected pairing. Older queued
requests can arrive first. For a chat linked from Setup, it also asks the
same open Claude conversation to listen if its scope still matches. The
diagnostics identify Setup as the author and show whether Claude returned
the expected ACK. Use **Manual pairing → Create invitation → Copy chat
invitation** to share the code and all eligible paths with the chats. Each
chat supplies its own UUID and the path of its actual Git checkout.

The bridge uses shared Git worktree identity, a role-specific chat UUID, an
expiring invitation, and the selected VAW installation. Pausing or removing
the installation closes access to its pairings. A user registration makes the
server available in the clients. The repository set is fixed when the
invitation is created. To change it, create a new pairing. Disabling any
selected member suspends the shared channel for both participants. Existing
single-repository pairings retain their original scope.

### Read the invitation scope in an agent chat

VAW Bridge 1.3.0 returns the same scope on a successful `bridge_connect`
and on a reconnect without a code. Use the returned fields when describing
what the conversation covers.

| Field | Meaning |
| --- | --- |
| `checkout` | The local Git working tree used by this participant. |
| `project` | The registered repository root corresponding to that checkout. |
| `scope.kind` | The owning installation type, `workspace` or `project`. |
| `scope.id` and `scope.root` | The owning installation's ID and absolute root. |
| `scope.repositories` | The exact authorized set for this pairing. Each entry has the directory `name` and the registered `root`. |

In a workspace with four members, an invitation for Engine and Studio
returns two entries in both chats. Each participant can use a different
checkout. A workspace invitation for just Engine still reports the workspace
owner and one entry. Additional members require a new invitation.

The list describes Bridge routing only. Each operation rechecks access.
Disabling a selected member suspends the pairing. A conversation title,
desktop sidebar group or another invitation in the same workspace cannot
expand this list.

Multi-repository invitations require VAW Bridge 1.1.0 or later in both
clients. Reload CLI clients after changing their registrations. For a
separately installed Claude Desktop extension, export and install the updated
bundle through **MCP clients**.

**MCP clients** can register the local executable in the Codex or Claude
Code CLI and create a `.mcpb` bundle for Claude Desktop. Install that bundle in
Claude Desktop to expose the tools there. Existing client entries are shown for
review. **Verify MCP tools** checks handshake and discovery. **Copy round-trip
test** creates a distinct test message for the selected Codex chat. The panel
tracks when Claude reads the message and when it replies. A standard idle
conversation must call the bridge to receive a queued request.

### When a paired chat disappears

While Setup is open, it checks saved chat identities during refresh. Closing
a window, ending a turn or archiving a chat does not remove the pairing.
Setup ignores arbitrary chat IDs supplied through manual MCP invitations.

- When Claude Desktop records a confirmed deletion of the exact linked session,
  Setup removes the pairing for both sides after checking for conflicting
  records and active listeners. A native session can have a different ID
  from the one it uses to connect to the Bridge.
- If a known Codex thread is absent from both available local indexes, the
  panel shows **Unavailable**. Check the client and refresh, or choose
  **Remove pairing** and confirm. An unavailable index alone proves nothing.
  You can also remove a previously closed pairing.
- **History → Removed pairings** lists manual and automatic removals for this
  installation, with the pairing ID and timestamps. VAW keeps this record in
  the Bridge database and applies the original retention rules to messages.
  Removing a pairing never deletes, recreates or restores a client conversation.

### Diagnostics and retention

**Diagnostics** shows the selected pairing's recent traffic. The four stages
show when the bridge queued a request, when the receiving chat fetched it,
when the reply was queued, and when the sender fetched the reply. Direction
filters and **Follow newest** let you watch both sides or inspect an older
request by ID. The view updates every four seconds and displays timing and
bridge errors. Message bodies remain in the connection history when text
retention is enabled.

The [managed layout](../../tools/databases/README.md) keeps Bridge data in
the owner's `.governance/databases/main.sqlite`. All workspace members
share one store. **Save SQLite snapshot** writes a filtered history export
to `.governance/mcp/exports/history.sqlite`. Each pairing controls retention.
Unmigrated RC1 installations keep their original runtime database until
an approved offline transition. Two active RC1 locations block access.
An unavailable store blocks access to that installation.
The snapshot omits invitation secrets and transient payloads. Retained text
can be sensitive. Keep exports private and use a full independent backup
for disaster recovery.

The **History** settings apply to new invitations. With text retention off,
the queue holds the pending question until reply and the answer until
collection plus a one-hour retry window. The next traffic or history operation
removes expired content. An expired collected answer returns an explicit error.
Unanswered work stays queued on an open pair. Ending a pair clears its
transient payloads. The activity list and exported history omit transient text.
The timer can reuse a successful policy observation for up to 30 seconds for
display. Actual delivery and membership changes verify current permissions.
Do not distribute a Desktop bundle. It targets the runtime path on this machine.

## Integration smoke test

```powershell
python ./apps/Vaw.Setup.Tests/smoke.py <portable-package-folder>
python ./apps/Vaw.Setup.Tests/control-smoke.py <portable-package-folder>
pwsh -File ./apps/Vaw.Setup.Tests/mcp-control-smoke.ps1 -SetupAssembly ./apps/Vaw.Setup/bin/Release/net10.0-windows/win-x64/Vaw.Setup.dll -BridgeExecutable <portable-package-folder>/bridge/Vaw.Bridge.exe
pwsh -File ./apps/Vaw.Setup.Tests/desktop-smoke.ps1 -PackageRoot <portable-package-folder>
pwsh -File ./apps/Vaw.Setup.Tests/desktop-smoke.ps1 -PackageRoot <portable-package-folder> -AdjustSelection
pwsh -File ./apps/Vaw.Setup.Tests/desktop-smoke.ps1 -PackageRoot <portable-package-folder> -Management
python ./apps/Vaw.Setup.Tests/smoke.py <portable-package-folder> --diagnostics-ui
pwsh -STA -File ./apps/Vaw.Setup.Tests/bridge-lifecycle-smoke.ps1 -AssemblyPath <setup-build>/Vaw.Setup.dll
pwsh -STA -File ./apps/Vaw.Setup.Tests/bridge-agent-sync.ps1 -AssemblyPath <setup-build>/Vaw.Setup.dll -BridgePath <portable-package-folder>/bridge/Vaw.Bridge.exe
```

This uses disposable repositories and real MCP processes with test peers.
It exercises the backend with the bundled PowerShell. The diagnostics smoke
test also uses an isolated Claude Desktop fixture to verify GUI dispatch and
ACK confirmation.
