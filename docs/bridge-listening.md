# Is a paired Bridge participant listening?

**Document ID:** bridge-listening
**Revision:** 1

## Read the participant status

For an open, enabled pairing in Bridge 1.3.0, read each chat's label at
the observation time shown under **Pairings**.

| Label | What Setup observed |
| --- | --- |
| **Not joined** | This role has no saved chat in the pairing. |
| **Paired only** | The chat is saved. Setup saw no active wait for it. |
| **Listening** | Bridge reported an active wait for this pairing, role and chat. The wait can be for an incoming request or a reply. |

For example, if Codex shows **Listening** and Claude shows **Paired only**,
both chats have joined. Only Codex had a reported wait at that refresh.
Neither label guarantees delivery or a reply. A timeout can end the wait
while the pairing stays open.

## Check the evidence

Use an authorized, recent observation from **Installed → Bridge → Pairings**
for the installation in question. Match the pair ID, shared repositories
and participant. Two pairs can share a title, and the starting checkout
can be just one of the shared repositories. Read the role, label and time
together. Last contact and a successful connection alone cannot establish
listening.

After a process exits, its wait can still appear active for up to six
seconds plus the refresh delay. The panel normally polls every four seconds.
If the observation is missing, stale or blocked, report the current state
as **unknown**. Preserve any displayed error. Older servers may omit waits.
No ping, reconnect or new wait is needed to interpret an observation.
**End pairing** permanently closes the connection for both chats.

For the implementation, see `BridgePresence.Role` in
[Setup](../apps/Vaw.Setup/BridgeWindow.Status.cs) and `Listening` and
`WaitCoreAsync` in [Bridge](../apps/Vaw.Bridge/BridgeStore.Activity.cs).
These explain the labels. A participant's actual state requires a separate
observation.

## Verify the documentation

The `documentationPilot` entry in [the project configuration](checkdocs.json)
identifies this guide as `vaw::bridge-listening`. Check the revision above
before using the agent handoff. From the repository root in PowerShell 7,
run the [reader](../tools/documentation/Resolve-Pilot.ps1).

```powershell
./tools/documentation/Resolve-Pilot.ps1 -RepositoryPath .
```

Expect this ID, revision and section. The reader checks the record under
`agentDirectory` against the entire guide's SHA-256 (UTF-8 with LF line
endings). If the record is stale or unavailable, read the guide directly.
If the guide cannot be verified, stop and report the gap. Neither file
grants access.

This pilot includes only the two declared texts. Keep code references,
runtime evidence and [older navigation help](../apps/Vaw.Setup/README.md#resume-or-end-a-conversation)
as pointers. For a guide without an ID, use its scope, repository-relative
path and unique heading together, with the file digest as its revision.
Skip ambiguous matches. Raw exports, build caches, dependency copies and
all undeclared files stay outside the lookup.
