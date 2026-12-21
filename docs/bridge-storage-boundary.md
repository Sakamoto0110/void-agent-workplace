# Which installation owns a Bridge pairing?

[T01](TODO.md#define-the-installation-boundary) · [Bridge storage](ROADMAP.md#bridge-storage)

The [second review](bridge-storage-rehearsal.md) covers the first split.
The [managed layout](../tools/databases/README.md) uses version 2 of the
private catalog and version 3 of the instance schema. Before a transition, RC1 uses one database per
runtime. [Database](../apps/Vaw.Bridge/BridgeStore.Authority.cs) selects
`mcp/bridge.sqlite` or the single existing legacy copy under
`.local/setup-bridge/`. Two copies, orphan sidecars or linked directories
block access. Managed stores never fall back to that layout.

## Selection rule

Give each workspace or standalone installation a fresh random UUID
(`installationId`). Bind it to the owner's governance ID in the private
`mcp/bridge-scopes.json` mapping and to the scope and kind in a single
local metadata row. The marker `mcp/bridge-scoped.required` prevents
automatic fallback if the map goes missing. Validate the owner against
the activation registry and the governance origin record before opening
the file. The registration remains authoritative. Names, paths, activation
IDs, profiles and Git remotes can recur across installations.

| Verified registration | Selected database relative to the registered owner |
| --- | --- |
| Workspace W with Engine, Editor, CLI and Studio | All four use W's `.governance/databases/main.sqlite`, including single-member invitations. |
| Standalone S also called Engine | S's own `.governance/databases/main.sqlite`. |
| W after a verified move | The same UUID at the new root. Reject stale locators. |
| Fresh installation N at W's old path | A new UUID. A retained W database blocks selection there. |

1. Resolve the checkout through the current [activation catalog](../src/VoidAgent.Activation/Resolution.ps1)
   and verified Git binding. Require one project and one resolved owner.
   Follow `ownerId` and `ownerRoot` for a verified workspace member, even
   when it has its own package receipt. Otherwise require a registered
   standalone project. A lost workspace claim cannot grant standalone access.
2. Apply the [scope guard](../scripts/bridge-scope.ps1) to the entry project.
   Require current setup, enabled skills, active lifecycle and effective
   owner permissions. Reject inspection-only, paused, `readOnly`,
   `blockCodex`, `blockClaude` or `deny/bridge` scopes.
3. Require one mapping matching the registration. Inspect only the derived
   local file, without creating it. Check its UUID, kind, activation ID and
   mapped, supported schema before reading pair data. Preserve the existing file
   and sidecar checks. If unavailable or inconsistent, stop for this owner.
   Never search a member, another installation, the global database or an
   export for a usable copy.
4. Resolve the invitation or saved pair **inside that store**. Require the
   checkout's Git identity in its exact [repository set](../apps/Vaw.Bridge/BridgeStore.Workspace.cs).
   An invitation for Engine and Editor excludes CLI and Studio. Recheck
   membership, binding, guard and Bridge switches for **every selected
   repository** before delivery. Preserve denials from overlapping owner
   and member switches when splitting the database. Retain role, chat and
   lifecycle checks.
   Repeat selection under the write lock after external checks as in
   [BeginAuthorized](../apps/Vaw.Bridge/BridgeStore.cs). Reject changes or
   timeouts. Cached display information grants no access.

A move requires an explicit verified rebind of the same owner and members,
including Git locations and any path-based pairing records. Preserve the
UUID and invalidate the old locator. A copied database alone proves nothing.
Keep missing, conflicting or legacy identities unavailable until reconciled.
Never infer a UUID from an RC1 path.

## Table inventory and retention

Every RC1 table below moves from the shared runtime to its selected workspace
or standalone installation during the rehearsal.
The writer column identifies who manages the rows. Keep existing retention
rules across the split. “Remove” means Setup's confirmed or verified chat
removal, which also closes the pair. Closing alone disables delivery.
Expiry is enforced on checks or pruning, without a scheduled deletion guarantee.

| Live table | Writer and purpose | Current retention and deletion |
| --- | --- | --- |
| `bridge_scope` | Bridge · owner switch | Updated in place. No timed or pair deletion. |
| `bridge_member` | Bridge · repository switch | Updated in place. No timed or pair deletion. |
| `pairing` | Bridge · invitation and history settings | Invitation valid for 15 minutes. Completed joins survive expiry. Close disables the pair and clears the invitation hash. Removal retains the parent and its retention settings. |
| `pairing_project` | Bridge · multi-repository routes | Retained with the parent through closure and removal. No timed purge. |
| `member` | Bridge · role, chat, checkout and last contact | Survives disconnect and closure. Deleted on removal. |
| `message` | Bridge · queue, replies and replay hashes | Apply the text and row rules below through removal. |
| `bridge_error` | Bridge · diagnostics | Prune when error age exceeds the pair's retention days, including after removal. |
| `bridge_listener` | Bridge · outstanding wait | Six-second renewable lease. Release at wait end, clear on close, prune expired or inactive leases. |
| `desktop_link` | Bridge · Desktop conversation | Clear on close. Prune for a disabled pair or expired invitation without a Claude member. |
| `desktop_probe` | Bridge · Setup probe result | Prune when the backing message disappears. |
| `pending_launch` | Setup · unconfirmed start | Delete on confirmation or close. Pruning disables expired starts and removes inactive markers. |
| `paired_launch` | Setup · chat launch receipt | Retain across closure. Delete on removal. |
| `workspace_launch` | Setup · workspace start marker | Retain with launch receipt. Delete on removal or parent cascade. |
| `native_claude_launch` | Setup · native session mapping | Retain with launch receipt. Delete on removal or parent cascade. |
| `pairing_removal` | Setup · removal reason, title and timestamps | Created on removal. No timed purge. Never a route to reopen a chat. |

The split adds three tables. Only the last lives in the global audit database.

| Added table | Writer and purpose | Retention and deletion |
| --- | --- | --- |
| `bridge_identity` | Offline controller · local installation, activation ID, kind and schema | Version 1 is active. Retirement writes −1. Ordinary uninstall keeps the retired row. Permanent uninstall removes the file. |
| `bridge_outbox` | Local transaction · pending administrative events | Delete only after global acknowledgement. Uninstall waits for delivery. |
| `bridge_audit` | Runtime · deduplicated administrative events | Persists across both uninstall modes. No automatic expiry in the rehearsal. |

**Messages.** With text retention off, replying clears the question.
Pruning clears collected answers after one hour. Closing clears both bodies.
With retention on, text expires with the row. Prune a replied message or
one on a disabled pair after the configured 1–3650 days, measured from
collection, otherwise reply, otherwise enqueue. Unanswered requests on an
enabled pair remain queued.

**Export.** The private history file contains projections of `pairing`,
`message`, `bridge_error` and, when present, `pairing_project` and
`pairing_removal`. A new snapshot replaces the previous file. Later pruning
does not edit earlier exports. Keep retained text private. The export cannot
restore the database or authorize a connection.

Sources include [schema, pruning and export](../apps/Vaw.Bridge/BridgeStore.cs),
[activity](../apps/Vaw.Bridge/BridgeStore.Activity.cs),
[Desktop](../apps/Vaw.Bridge/BridgeStore.Desktop.cs),
[launch receipts](../apps/Vaw.Setup/BridgeStore.Launch.cs) and
[removal](../apps/Vaw.Setup/BridgeStore.Sessions.cs).

## Uninstall in the isolated generation

After [uninstall](../apps/Vaw.Setup/README.md#uninstall-a-workspace) records
its approved deletion journal, revoke access and retire the UUID on either uninstall.
Close pairs, clear transient data and preserve removal records. Ordinary
uninstall retains the local store under its original retention rules.
Permanent uninstall also removes the verified local database and sidecars
with its governance folder. Removing a member cannot delete a workspace
store. Keep administrative events in VAW keyed by stable event, installation
and affected pair IDs, with action and time. Exclude chat identities, titles,
message bodies, raw errors and invitation material. Reinstall never revives a
pair. Without an active collector there is no background pruning of a retired
store. Review retention of retired data and global audit events before live adoption.

## Reproduce the design check

```powershell
pwsh -NoProfile -File ./tests/BridgeStorageBoundary.Tests.ps1
```

The test compares this inventory with literal table declarations in both
applications. Disposable synthetic records model registration, policy,
Git identity, store metadata and invitation selection. This tests routing
decisions only. The [physical rehearsal](bridge-storage-rehearsal.md) covers
Git, SQLite, delivery, migration, rollback and uninstall separately.
