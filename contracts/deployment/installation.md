# Local installation hooks for deployment/1

The [GitHub provider](github.md) handles hosted Git operations, Actions, release assets and recovery. Each installation supplies its build, baseline and consumer observations. An authenticated agent can inspect an installation without being able to publish on its behalf.

## Register a product

1. Identify the registered owner. A workspace owns every member and consumer in one transaction. A standalone project owns itself.
2. Implement the hook at **.governance/state/deployment-config/installation.ps1** under the owner root. Keep it in private installation state, outside the candidate source tree. The path is fixed by the host. Use the same location for the separate GitHub CLI binding file named **github.json**.
3. Compute SHA-256 for the exact files on disk. Include both paths and lowercase digests in the policy recipes. Use paths relative to the deployment store, with forward slashes. A workspace uses its own root. For a standalone project the store is its parent and the first path component is the registered project directory. For example, a project in **Catalog** references **Catalog/.governance/state/deployment-config/installation.ps1**.
4. Reconstruct an approved prior selection from durable release receipts and actual package bytes. Verify the prior commits, trees, versions, active generation, consumer identities and published assets. Retain the prior artifacts and proofs inside the owner's **.governance/state/deployment-assets/**. The prior package set must pass the current qualification matrix. Never invent a prior selection to unblock admission.
5. Prepare the exact operation and review its input hashes, including the installation hook and GitHub binding. An approval covers this request, journal revision, account and policy. Replacing the hook invalidates the approval. Publication needs a separate review of the integrated snapshot. The hook cannot approve a snapshot.

An installation hook is **trusted local code**. Review it like a build service. Use a protected location, restrict writes and pin any additional recipes under the same configuration directory. Avoid executing untrusted product code in the host account. Run product toolchains under appropriate isolation. A recipe pin detects drift but cannot sandbox a script or enforce filesystem ownership. A consumer that ignores the admission barrier cannot be safely enrolled.

## Protocol

The host launches a fresh noninteractive PowerShell 7 process with profiles disabled and a minimal environment. The working directory is the hook's directory. The host accepts a PowerShell executable under Program Files or in the selected VAW Setup package. The request cannot specify an executable. No GitHub CLI credentials are forwarded. A hook must finish its work before returning and must never start a detached worker. Build and consumer adoption calls have a six-hour ceiling. Other calls have a ten-minute ceiling. CI clocks are independent. Each active call remains subject to revocation and expiry.

Read one UTF-8 JSON document from standard input to EOF. The fields are shown below. All paths in nested documents use the same store-relative convention.

| Field | Meaning |
| --- | --- |
| contract | deployment/installation/1 |
| nonce | Unique string for this invocation. Echo it on the reply. |
| verb | Operation in the table below. |
| operation | Enclosing coordinator guard, such as qualify-candidate/catalog or recover/select. |
| root | Absolute deployment store root. |
| governance | Relative governance root for the installation. |
| scope, attempt, requestSha256 | Registered owner, attempt key and digest of the exact request. |
| input | Verb-specific data. |

Write one UTF-8 JSON object with exactly **nonce** and **result** to standard output and exit successfully. The whole response is limited to 16 MiB. A boolean reply must use a real JSON boolean. Return a nonzero exit code on failure. Keep detailed diagnostic evidence on the installation side. Raw process diagnostics are excluded from the deployment journal.

| Verb | Input fields | Required result |
| --- | --- | --- |
| selected | Empty object | Read the effective **Selection** with generation and snapshot. |
| recoverable | previous, identity | True only after checking the prior approval and recoverability. The host separately checks all pins. |
| build | member, source, plan, commit, phase, inputs, output | A qualified **Package** for the requested commit and tree. The inputs map contains only direct dependency packages for this phase. |
| barrier | Empty object | True while consumer entry is closed. |
| set-barrier | closed | Apply the consumer barrier change and return true on success. |
| select | current, selection, identity | Under the closed barrier, compare the active baseline against current and atomically select the next generation. Return true on success. |
| adopt | consumer, target | Resolve the selected artifacts into the named consumer and return true on success. Require the target to be current and the barrier closed. |
| observe | consumer | Report the live generation and products from the actual resolver or running consumer. |
| verify | selection, identity | True only after functional activation checks for that exact selection. |

The installed dispatcher adds an input field named **decision** to select, set-barrier and adopt. It contains the nonce of the consumed owner decision in compact hexadecimal, the planSha256 and the receiptSha256. The host hashes its canonical redemption bytes. An installation that needs native proof must match the receipt to the active, unexpired approval, scope, request, policy and operation. Promotion must match the approved integrated snapshot. Keep the native evidence independently of the expiring live grant. The receipt conveys no permission to start another operation.

### Waiting for an integrated build

An integrated build may signal a missing worker handoff before writing any output. Exit with code 75 and return a single JSON object with nonce, status set to BUILD_PENDING, attempt, requestSha256, member, commit and tree. Match the requested integrated Git commit and tree exactly. An incomplete or invalid sealed bundle must fail qualification. A candidate call cannot use this signal. Other unsuccessful exits remain failures.

The coordinator persists the wait and releases the process while keeping the attempt reserved. Stage the independently produced artifacts for that exact integration and seal the manifest last. Review a fresh resume against the saved journal or request rollback. Resuming verifies the recorded merge and continues qualification. Neither the wait nor a successful import authorizes publication.

### Native baseline admission

Acquire the baseline barrier with the current generation, snapshot and request identity. The guarded selector references immutable activation history. Ordinary governed readers, including earlier adapters, reject it until the matching operation completes. Reuse that identity after interruption. Select under the barrier and propagate in dependency order. The native service verifies registration, sources, step receipts and outputs before reopening. Restore a previously approved snapshot at a new generation during recovery. Never rewrite the selector by hand. Direct product processes outside these entrypoints are outside this admission protocol.

The [wire records](../../apps/Vaw.Deployment/Contracts.cs) use camelCase. Preserve case-sensitive dictionary keys and snapshot order when converting to and from a native baseline. The host computes the snapshot identity over the canonical serialized snapshot. An observation for one consumer has the following shape with an illustrative digest.

~~~json
{
  "generation": 8,
  "products": {
    "catalog": {
      "catalog.json": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    }
  }
}
~~~

Report the SHA-256 of every effective asset for each product. A matching generation with mismatched bytes fails verification. For extracted packages, verify the extracted files against their manifests and confirm the package provenance. Returning digests copied from the planned selection defeats adoption checks.

## Build and recovery

Read the tree pinned in **plan.treeSha**. The hosted merge commit may not exist in the local checkout. The provider checks that the hosted tree matches the admitted source tree. The integrated build records the exact hosted commit in **commit**. Keep candidate and integrated outputs separate. A build must cover every platform and configuration, run all required tests, record its toolchain and provide proof and artifact pins under **output**. This directory is inside the owner's deployment-assets tree, grouped by attempt, phase and member. For every dependency, record both its consumed digest and its effective version, commit, input pins and observation evidence in **resolved**.

Use the existing product baseline and barrier mechanisms when adapting a real installation. Reserve baseline mutations for a single writer. Preserve the preceding approval and selection so that a rollback can activate the same immutable snapshot in a new generation. Retain all inputs through the recovery period. On retry, probe the destination before changing anything. Use the attempt key, phase, member and hashes to identify repeated work. Never use a per-invocation nonce as a durable operation key.

The coordinator persists intent before effects and verifies the destination after each step. If a write succeeds but the reply is lost, the next invocation must tolerate the already-applied result. Reopening the barrier requires confirmation of the selection, consumer bytes and activation checks. Cancellation or loss of authority can interrupt a hook after an effect. Review the journal and reconcile the destination before retrying.

## Runnable example

The [catalog hook](../../tests/Deployment/AgentInstallation/installation.ps1) implements every verb for a project that ships a versioned catalog.json. Its [isolated driver](../../tests/Deployment/AgentInstallation/Program.cs) creates a temporary repository and prior release, leaves an uncommitted edit in place, builds the Git tree, checks the consumer and recovers the previous snapshot. The fixture uses an in-memory remote, an explicit test-only decision and local synthetic CI responses. It uses no live credentials, repositories or installation state.

Run on Windows in PowerShell 7.5 or later with Git for Windows and a .NET 10 toolchain. Keep build output outside the source tree and outside disposable runtime authority paths.

~~~powershell
$artifacts = Join-Path ([IO.Path]::GetTempPath()) ('vaw-hook-build-' + [guid]::NewGuid().ToString('N'))
$project = 'tests/Deployment/AgentInstallation/AgentInstallation.csproj'
dotnet build $project --artifacts-path $artifacts -p:NuGetAudit=false
if ($LASTEXITCODE) { throw 'Build failed.' }
dotnet "$artifacts/bin/AgentInstallation/debug/AgentInstallation.dll" (Join-Path $PSHOME 'pwsh.exe')
if ($LASTEXITCODE) { throw 'Installation test failed.' }
~~~

The sample's file-backed reader and barrier apply only to this catalog. Replace them with the actual consumer probes, admission controls and baseline service for the target project. Do not install the fixture in a product.
