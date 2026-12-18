# Agent delivery with GitHub CLI

Use the installed Codex or Claude project binding and PowerShell 7 on Windows. The source runtime owns the executable, shared writer, registrations, approvals and recovery watermarks. The project supplies reviewed [installation hooks](installation.md), the policy, candidate and journal. The [GitHub provider](github.md) verifies the approved identity and each destination.

## Inspect first

~~~powershell
$entry = Join-Path $skillDirectory 'vaw.ps1'
& $entry deployment auth
& $entry deployment status -RepositoryPath $projectRoot
~~~

`auth` queries the current github.com user with the GitHub CLI installed under Program Files. Setup has the same check under **Advanced → Deployments**. When signed out, choose **Sign in with browser** or run [gh auth login](https://cli.github.com/manual/gh_auth_login) with `--hostname github.com --web`. The user completes the sign-in. Keep credentials out of commands, requests, evidence and chat. The worker ignores token and host overrides. It asks the installed CLI for the session credential privately and verifies the numeric user and repository IDs before each remote write.

`status` reports the local binding, agent host, missing configuration files and recorded attempts. A member inherits the workspace owner. Use the returned `agentPrerequisites.ownerRoot` for all operations. Local inspection does not verify remote state. The host requires a protected base, an existing recoverable stable GitHub release per member, a verified prior selection, consumer observations and the declared CI checks. A first publication needs separate bootstrap qualification. Never invent a prior release. A consumer may pin its Engine SDK as a build input without adding the Engine as a publication target.

## Configure the owner

Store the reviewed GitHub binding and installation script under `.governance/state/deployment-config/` in the owner root. The following binding uses illustrative IDs. Provide every member with the exact repository ID, case-sensitive name and workflow identities. Match the policy remote to `owner/name`. Bind required job names in the policy to the numeric publisher ID serialized as a string. An empty workflow list requires a reviewed CI exemption. This GitHub-only host rejects package feeds. NuGet requires its own approved provider.

~~~json
{
  "contract": "deployment/github-cli/1",
  "scope": "sample",
  "accountId": 123,
  "members": [{
    "member": "sample",
    "repository": { "id": 456, "owner": "example", "name": "Sample" },
    "workflows": [{
      "id": 789,
      "path": ".github/workflows/ci.yml",
      "blob": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "publisherId": 12345,
      "candidateEvent": "pull_request",
      "integratedEvent": "push",
      "candidateInputs": {},
      "integratedInputs": {}
    }],
    "feedIdentity": null,
    "nuGetPackages": {}
  }]
}
~~~

Prepare policy and request files using the exact UTF-8 `Wire.Bytes` representation in [Contracts.cs](../../apps/Vaw.Deployment/Contracts.cs). Pin the policy hash in the request and both recipe hashes in the policy. Use the request prefix from status, for example `6-sample-release`. The length and owner prefix keep recovery keys distinct across registrations. Include full Git hashes, generation, prior snapshot digest and the attempt key. See the [standalone and workspace examples](../../tests/Deployment/AgentDispatch/Program.cs). Protect the local records using the same trust boundary as the VAW installation. Files shared by processes with the same OS identity do not enforce human identity.

## Review and execute

~~~powershell
$inputs = @{
    RepositoryPath = $ownerRoot
    PolicyPath = '.governance/state/deployment-config/policy.json'
    RequestPath = '.governance/state/deployment-config/request.json'
}
& $entry deployment plan @inputs
& $entry deployment prepare -Operation run @inputs
~~~

Show the owner the account, members, destinations, source and base hashes, proposed versions, workflow and recipe pins, prior selection and `planSha256`. Prepare checks the installation and identity without executing hooks or changing GitHub. The host checks the actual release and branch state during authorized execution.

The source-only decision recorder requires explicit owner authorization for the exact displayed digest. Never derive permission from a request or sign-in. A grant allows one start, including automatic observation of pending CI and reviews, and expires after 12 hours by default. Removing the recorded decision revokes future effects. An interrupted process may leave a remote effect to reconcile.

~~~powershell
# Owner operation at the source runtime, separate from the agent adapter.
& "$runtime/operations/approve-deployment.ps1" @inputs -Operation run -PlanSha256 $reviewedDigest -ApprovalReference $ownerDecision
# Authorized agent command.
& $entry deployment run @inputs -PlanSha256 $reviewedDigest
~~~

Read the JSON outcome and the journal. A zero exit reports a terminal state. Only `COMPLETED` represents a successful delivery. Exit 2 requires inspection. Exit 1 reports a refused command or execution error. Exit 130 stops local observation. Waits and remote writes already sent can outlive the process.

At `BUILD_PENDING`, read the member, commit and tree in the recorded reason. Have the isolated build worker seal that exact integrated import. Review a new resume for the same attempt or choose rollback. The completed merges stay recorded throughout the wait. There is no automatic publication or CI polling during this state.

At `AWAITING_APPROVAL`, run `deployment prepare -Operation resume` with the same inputs. Review the actual integrated snapshot and obtain a new decision for that digest before `deployment resume`. Use the same sequence for retry, abort, rollback or supersede. Each action is bound to the latest journal revision and requires its own grant. A terminal resume can release a stranded reservation after an interruption. A rollback of a completed deployment additionally requires that its generation is still selected.

## Installing the host

Publish [Vaw.Deployment.Agent](../../apps/Vaw.Deployment.Agent/Vaw.Deployment.Agent.csproj) for win-x64 from the reviewed revision. Select its single executable with [Install-DeploymentHost.ps1](../../operations/Install-DeploymentHost.ps1) at the source root. The selector in `registry/deployment-host/current.json` pins the full revision and SHA-256. Keep the previous executable available for inspection. Switching hosts changes the review digest and grants no new authority.

Selector version 2 identifies `tools/vaw/deployment/win-x64/Vaw.Deployment.Agent.exe`.
The reader verifies the embedded revision and file digest. Version 1 resolves
only its original revision directory during migration. A missing or mismatched
selection blocks execution. There is no automatic fallback.

On replacement, provide the reviewed prior selector digest. The installer
retains the preceding executable and exact selector in
`recovery/deployment-host/previous/`. Inspect both files before recovery.
If a switch is interrupted, preserve pending files and reconcile both pairs
before selecting a verified build. An archived executable grants no authority.
