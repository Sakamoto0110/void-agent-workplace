# VAW Setup

VAW Setup is a dark Windows desktop client for the VAW installation commands.
Open `Vaw.Setup.exe` from the extracted portable package. The package includes
VAW, the bridge and PowerShell 7.6.9. Git for Windows must be available on
`PATH`. Keep the runtime at a stable location after registering installations.

Use **Runtime settings** to select an existing VAW root or another PowerShell
7.5+ executable. The installation list caches its last verified results when the
runtime is unavailable. The installation index and receipts remain in VAW.
Set `VAW_SETUP_SETTINGS_DIR` to an absolute directory when running with
isolated desktop preferences or a disposable validation profile.

## Build

The build requires a VAW source checkout, the .NET 10 SDK and PowerShell 7.

```powershell
pwsh -ExecutionPolicy Bypass -File ./apps/Publish-VawSetup.ps1 -Zip
```

The script verifies the version-specific PowerShell archive against the checksum
from [the PowerShell release](https://github.com/PowerShell/PowerShell/releases/tag/v7.6.9).
It accepts a previously downloaded copy with `-PowerShellArchive`. The output is
a standalone Windows x64 folder with an optional ZIP. It carries the permanent
worktree-closure retirement and the owner hold on workspace deployment.

## Manage installations

**Setup** accepts a repository root or a parent workspace folder. You can
initialize an empty repository, including one without a remote or first commit,
and install the local profile. The capabilities and skills tabs read the
selected VAW runtime's versioned registry, adapter manifests, and retirement
records. Without a project only the required capabilities and their compatible
skills are available. Discovering a project evaluates the full catalog and
shows the reason for restricted entries. Eligible choices start enabled on a
new project. **Discover** rereads the catalog and preserves disabled choices
for the current project. **Apply installation** is the separate write action.
If a Git remote needs a profile selection, choose a matching approved profile
in Setup or choose **Use local profile**. Discovery previews the choice before
any binding is written. Load additional profiles in **Advanced paths and binding**.

The project flow previews exact profile and
capability selections, each adapter's skills, paths and replacement intent.
Default packages stay in the project's VAW-managed artifacts. Advanced settings
can direct them to existing ignored native skill directories using VAW's usual
destination checks.

A workspace is a container for member repositories. Register the workspace and
configure its selected member repositories. Governed workspace selections are
observed through their declared VAW definitions and existing activations.
Deployment transitions follow the owner-approved procedure. Workspace and standalone
project registrations retain separate installation identities and removal plans.

**Installed** exposes validation, pause, full disable, resume, and previewed
uninstall. Governance removal uses the exact two typed confirmations required
by the CLI. Git inventory and artifact cleanup-policy plans are read-only.
Worktrees and branches are displayed in report mode.

In **Installed**, **Review configuration** reads the current package selections
and restrictions for the project or workspace members. A selected item can still
be frozen or blocked. Use **Edit project configuration** to start an editable
draft from an installed project's saved package selection. Review the changes and
use **Apply installation** to replace its packages.

## Pair Codex and Claude

Open the selected installation's **Claude ↔ Codex** panel. Choose a member
repository and choose **Find open Claude chats**. Select the destination and
choose **Link and test selected chat** to send an invitation and an ACK request
to that Claude Desktop conversation. Open a conversation with the VAW Bridge
MCP tools loaded and an empty composer. Setup checks the conversation again
at dispatch.

**Send ping** queues another test for the selected pairing. For a chat linked
from Setup, it also asks the same open Claude conversation to listen. The
diagnostics identify Setup as the author and show whether Claude returned
the expected ACK. Use **Manual pairing** to copy the active invitation into
an existing Codex chat or to send the invitation manually to both chats.

The bridge uses shared Git worktree identity, a role-specific chat UUID, an
expiring invitation, and the selected VAW installation. Pausing or removing
the installation closes access to its pairings. A user registration makes the
server available in the clients. The invitation governs access per project.

**Set up MCP clients** can register the local executable in the Codex or Claude
Code CLI and create a `.mcpb` bundle for Claude Desktop. Install that bundle in
Claude Desktop to expose the tools there. Existing client entries are shown for
review. **Verify MCP tools** checks handshake and discovery. **Copy round-trip
test** creates a distinct test message for the selected Codex chat. The panel
tracks when Claude reads the message and when it replies. A standard idle
conversation must call the bridge to receive a queued request.

**Diagnostics** shows the selected pairing's recent traffic. The four stages
show when the bridge queued a request, when the receiving chat fetched it,
when the reply was queued, and when the sender fetched the reply. Direction
filters and **Follow newest** let you watch both sides or inspect an older
request by ID. The view updates every four seconds and displays timing and
bridge errors. Message bodies remain in the connection history when text
retention is enabled.

The active database lives at `.local/setup-bridge/bridge.sqlite` in the selected
VAW runtime. The bridge updates it independently of the setup window. Each
pairing chooses its history retention and whether to keep text. **Save SQLite
snapshot** writes `data/bridge/history.sqlite` in the VAW repository. The
snapshot contains historical rows and the selected text, and omits invitation
secrets and transient payloads. Review the snapshot before committing it.

## Integration smoke test

```powershell
python ./apps/Vaw.Setup.Tests/smoke.py <portable-package-folder>
pwsh -File ./apps/Vaw.Setup.Tests/desktop-smoke.ps1 -PackageRoot <portable-package-folder>
python ./apps/Vaw.Setup.Tests/smoke.py <portable-package-folder> --diagnostics-ui
```

This uses disposable repositories and real MCP processes with test peers.
It exercises the backend with the bundled PowerShell. The diagnostics smoke
test also uses an isolated Claude Desktop fixture to verify GUI dispatch and
ACK confirmation.
