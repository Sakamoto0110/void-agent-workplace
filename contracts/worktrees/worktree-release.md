# Release an assigned worktree

Contract `void.worktree-release/1`. A worker can release one assigned Git
checkout after its new commit has been handed off and accepted. The coordinator
owns the topic branch. Release uses ordinary Git worktree removal with no force
option. The workflow has no deployment entrypoint.

## Repository setup

For installed use, select `worktree-release/1` in the project profile. The
owner provisions `vaw-worktree-release/authority.json` in the repository's
common Git directory. Obtain that directory from the primary checkout with
`git rev-parse --path-format=absolute --git-common-dir`. The command never
creates a coordinator authority or accepts one as an argument.

```json
{
  "schemaVersion": 1,
  "coordinator": "coordinator-thread",
  "tokenSha256": "<64 lowercase hexadecimal characters>"
}
```

The coordinator, each worker and each participating consumer use separate
private session credentials. Generate each credential in that participant's
shell. Share only the fingerprint with the owner or coordinator, as applicable.
Each operation reads the caller's credential from `VAW_WORKTREE_RELEASE_TOKEN`.

```powershell
$bytes = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
$env:VAW_WORKTREE_RELEASE_TOKEN = [Convert]::ToHexString($bytes).ToLowerInvariant()
[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
```

The authority file and release records belong to the repository administrator.
The credentials separate participants using the command. An unrestricted shell
with write access to Git administration can bypass the protocol. Use owner
controls for that access. Never infer that an unregistered editor, process or
agent has stopped from a clean Git status alone.

## Run a release

Use PowerShell 7 and the same `-Id` and absolute `-RepositoryPath` on every call.
`-RepositoryPath` identifies the primary checkout. The commands below show the
arguments after `vaw.ps1 worktree-release` and the common options.

| Role | Action and additional arguments | Effect |
| --- | --- | --- |
| Coordinator | `register -WorktreePath <path> -Owner <worker> -OwnerTokenSha256 <hash> -Reason <purpose> -ExitCondition <condition>` | Assign an existing linked topic checkout before work begins. Record the starting Git commit and checkout identity. |
| Participant | `use -LeaseId <id> -Reason <purpose>` | Register use before accessing the checkout and keep the lease until the last use ends. |
| Participant | `release-use -LeaseId <id>` | End the caller's own use. Leases persist until released. |
| Worker | `handoff -Commit <full-sha> -Handoff <reference>` | Record the new clean topic tip and reference to the handoff delivered to the coordinator. |
| Coordinator | `accept -Commit <full-sha> -ConfirmIdle` | Accept that exact handoff once all leases have ended. Confirm that all affected agents, editors and processes have stopped using the checkout. Seal admission to further uses. |
| Coordinator | `reopen` | Withdraw acceptance before removal if work or access must resume. A new handoff and acceptance are required. |
| Worker | `close -ConfirmIdle` | Confirm idle again and leave the checkout before running the command. Release the checkout while admission is sealed. |
| Any reader | `status` | Read the record, handoff, and outstanding uses. Credentials and fingerprints stay out of the output. |

Release verifies the exact Git worktree registration and branch tip again under
the same lock as lease operations. Modified, staged, untracked, ignored, or
hidden index content blocks removal. Git locks and unfinished Git operations
also block removal. If removal is interrupted, the record stays closed to new
uses. The assigned worker may retry, and release will only reconcile a missing
checkout when its registration and private Git directory are both gone and the
branch still points to the accepted commit.
