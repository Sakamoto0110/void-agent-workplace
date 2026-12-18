# GitHub delivery for deployment/1

## Authority and qualification

The Setup viewer and `DeploymentWorker.Open` support inspection. The [agent host](agent.md) uses `DeploymentWorker.OpenAuthorizedCli` for a verified GitHub CLI account. An App installation can use `DeploymentWorker.OpenAuthorized`. It supplies a canonical local VAW root, the scope, SHA-256 of the exact serialized request and SHA-256 of the approved binding through `IHostedDeploymentInstallation.DeploymentApproval`. Resolve these values from the installation's reviewed records. Never derive approval from an incoming request. The host must authorize the requested action in `Guard` and withdraw the approval when it expires or is revoked.

The worker requires the separate [owner release](deployment.md#owner-decision-and-installation-approval) before taking a writer. The provider rechecks the release, request, policy, binding and host approval as it dispatches effects, including when a token is cached. The selected credential provider, approved destinations, baseline, CI evidence and publication approvals remain mandatory where applicable. The release does not authorize an unprotected base or enroll any installation.

The offline suite exercises the GitHub protocol with controlled responses. A separate online qualification must prove behavior on explicitly authorized destinations, including repository rules, actual credential permissions, workflow events, draft visibility and registry provenance. A qualification under the owner's user identity does not qualify App authentication. No product repository is enrolled by default.

### Exception for an unprotected base

An installation host can supply an `UnprotectedBaseApproval` for a single reviewed Git operation. It binds the repository ID and exact owner/name, base branch, observed base commit, candidate commit and operation ID. The base must report an explicit protection state. A missing value, another destination or a changed source fails admission. Requests, recipes and project settings cannot grant this exception. The normal worker supplies no exception.

The exception waives only the local requirement that the base already be protected. GitHub still enforces its rules. The host must retain the owner decision and the exact source, destination, policy and workflow identities. Each mutation rechecks the original grant and applicable refs. Recovery may use only a proven compensating change for that integration. These checks do not release the independent deployment hold or confer publication authority.

## GitHub App installation binding

The installation owns the store, governance root, expected policy, independent SHA-256 approval for `bindings/github.json`, signing handle, build environment, baseline selection, adoption checks, feed implementations and snapshot approval. The policy also lists the exact binding bytes in `recipes`. A binding covers every member, including members with reviewed CI exemptions. A single App installation must cover the entire set. The following example uses synthetic IDs.

~~~json
{
  "contract": "deployment/github/1",
  "scope": "sample",
  "clientId": "ExampleClientId",
  "installationId": 1234,
  "botUserId": 5678,
  "members": [
    {
      "member": "sample",
      "repository": { "id": 110, "owner": "example", "name": "sample" },
      "workflows": [
        {
          "id": 220,
          "path": ".github/workflows/build.yml",
          "blob": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
          "publisherId": 330,
          "candidateEvent": "pull_request",
          "integratedEvent": "workflow_dispatch",
          "candidateInputs": {},
          "integratedInputs": { "stage": "integrated" }
        }
      ],
      "feedIdentity": null,
      "nuGetPackages": {}
    }
  ]
}
~~~

The matching member uses `remote` equal to `example/sample`. Each required job names its exact workflow path and the decimal publisher ID as a string. The workflow blob is the Git object ID of the committed YAML file. Workflow updates require separate review before delivery. The source must be a full checkout with its own object store, the approved base in its ancestry and a fresh topic. An unchanged member with CI requires a fresh dispatch at each gate.

Keep secrets out of workflow inputs and recipes. The installation supplies a host-owned RSA signing handle. The transport limits [installation tokens](https://docs.github.com/en/rest/apps/apps#create-an-installation-access-token-for-an-app) to a single repository and the permission needed for the request, checks the grant and refreshes before expiry. A read may renew once on authentication failure. A lost write response requires reconciliation. Journal entries contain deployment evidence, never access tokens or private keys.

## Passing a public SDK to a dependent workflow

Use a direct `dependsOn` edge from the consumer to the producer. The installation pins both workflow files and the exact producer job. Both workflows must support `workflow_dispatch` for both phases. The producer builds the candidate without publishing it. Pin any required non-publishing switches in its static inputs. Add the following optional `handoff` object to the consuming workflow in either GitHub binding.

~~~json
"handoff": {
  "member": "engine",
  "workflow": ".github/workflows/package.yml",
  "check": "package",
  "artifact": {
    "name": "public-sdk",
    "archive": "engine-sdk-1.2.3.zip",
    "catalog": "sdk.json",
    "receipt": "release.json",
    "shippingProfile": "profiles/shipping/Release/profile.json"
  },
  "inputs": {
    "repository": "sdk_repository",
    "run": "sdk_run",
    "artifact": "sdk_artifact",
    "archiveSha256": "sdk_archive_sha256",
    "catalogSha256": "sdk_catalog_sha256",
    "receiptSha256": "sdk_receipt_sha256"
  }
}
~~~

The six values under `inputs` are destination field names. They must be unique and separate from both sets of static inputs. The outer Actions ZIP contains the receipt and the package archive. The catalog and shipping profile are inside the package archive. This mapping supports the version 1 public SDK receipt and catalog format. The archive limit is 96 MiB per compressed layer, with at most 4096 entries and 192 MiB of expanded data per layer.

1. Observe independent members in dependency order. A consumer waits for fresh success on each direct dependency. Within a producer, finish ordinary checks first so a packaging workflow that reuses CI cannot cancel an automatic check. Deferred checks have no missing-result clock until eligible.
2. Confirm the phase, workflow revision, repository, run, attempt, publisher, job, check ID, source and tree. Download exactly one unexpired artifact. Only the GitHub API request carries credentials. Verify the archive digest, receipt, source commit, version, catalog, public shipping build and file inventory without executing or extracting SDK code.
3. Recheck the run and artifact after transfer. Bind the six actual input values, proof and request to the consumer dispatch intent in `Recovery/deployment/actions` before sending it. Save the returned run ID. Reopening the worker revalidates the remote metadata and pinned proof. A lost acknowledgement requires reconciliation.
4. Repeat the process after integration with a distinct run and artifact. Any change to the upstream proof after the consumer dispatch blocks reuse of the earlier consumer result. A fresh attempt must qualify the new inputs.

## Execution and identity

The installation can supply reviewed release notes for each publishing member. Supply plain UTF-8 text with LF line endings and no reserved ownership marker. The ticket pins the notes by digest before the first draft request. Every subsequent inspection checks the full public text and the separate hidden ownership marker. Changes to either require reconciliation. Existing marker-only tickets retain their original representation.

1. `DeploymentWorker.Open` composes the providers from trusted services. `Inspect` returns the last journal digest and attempt. A new attempt uses the empty digest. Every subsequent decision must name the exact revision it reviewed. The coordinator checks it under the writer lease.
2. `RunAsync` belongs to the installation host. The worker releases the writer during waits and keeps the attempt reservation. Closing Setup stops only its local refresh. Canceling a worker wait leaves the attempt and hosted jobs intact. A replacement worker reopens the same inputs, reads the journal and resumes explicitly. PR review polling yields after 60 one-minute intervals. The [per-member CI policy](deployment.md#ci-wait-policy) governs queue, runtime, missing result and outage windows independently.
3. Record the original remote base, source commits, source head and expected tree. The provider creates a dedicated topic without rewriting existing refs. It checks repository ID, protected base, merge settings, PR head, author and operation marker. A changed base blocks the operation. GitHub can race a base update during merge, so the result must also pass ancestry and tree validation.
4. For each required job, validate the approved actor and record the workflow, event, repository, run ID, run attempt, job and check IDs, publisher and SHA evidence. A PR test merge must have the expected parents and tree. Keep its SHA separate from the workflow head and actual integrated commit. An admitted [workflow dispatch](https://docs.github.com/en/rest/actions/workflows#create-a-workflow-dispatch-event) requires a returned run ID. Ambiguity cannot trigger a second dispatch. Only an explicit retry may [repeat failed jobs](https://docs.github.com/en/rest/actions/workflow-runs#re-run-failed-jobs-from-a-workflow-run). Recheck retained successes against the [job inventory](https://docs.github.com/en/rest/actions/workflow-jobs) and their original check IDs.
5. After merge, squash or rebase, record the actual integration SHA and resulting commits. A lost merge acknowledgment is reconciled against the same PR and verified tip. Rebuild and recheck every member against its actual integration. For each dependency the trusted builder must record the observed version, commit, a pinned observation file and the named input bytes. A declared package digest alone cannot qualify a hosted dependent.
6. Require approval for the resulting snapshot. Prepare all stable release drafts and verify the entire set before publishing the first one. Before each promotion recheck already published releases, current tags, CI, remote tips and asset hashes. Verify visibility, latest selection and any feed receipt again before activating the whole snapshot. The final barrier opens only after effective adoption by every declared consumer.

## Recovery limits

After a create-only push, a partial positive report with valid packet framing
can trigger one read-only reconciliation. The remote topic and commit tree
must match the approved plan. The Git advertisement must confirm the same
topic and base without conflicting names. The host rechecks the repository,
base and topic and rejects unexpected pull requests. A negative status, a
different ref, an unknown record or invalid packet framing stops execution.
Losing the transport response still requires a reviewed resume. Reconciliation
never sends another pack.

| Observation | Required response |
| --- | --- |
| Pending owned PR | Close only the recorded unmerged PR and verify its final state. Preserve topics, source branches and checkouts. |
| Confirmed integration at the exact current tip | Propose a compensating PR with the previous tree. Record the new SHA and verify the restored content. Later commits or a conflicting PR require review. |
| Missing reply for a draft, asset or publication | Inspect the recorded intent and owned destination before proceeding. Ambiguous ownership or missing evidence stops the operation. |
| Mutable release still owned by the attempt | Verify withdrawal to a private draft and restoration of the previous latest release. A residual tag keeps recovery pending. |
| Unknown receipt, immutable public release or possible registry upload | Keep recovery blocked until independently reconciled. A corrective version may be required. Withdrawal cannot revoke existing downloads. |
| Partially activated baseline | Keep consumption closed. Restore the previous complete snapshot with a monotonic generation and verify all consumers and external effects before reopening. |

GitHub publication across repositories has a visibility window between individual releases. The shared baseline only advances as one set. The provider requires a verified previous stable release with a resolvable tag and verifiable assets. First releases and prerelease channels need separate qualification. NuGet distribution is opt-in and requires an installation-supplied `INuGetFeed` with matching identity and evidence of the original payload digest. A registry signature can change archive bytes. A post-signing hash or matching version alone is insufficient.

The durable attempt lives under `.governance/state/deployments`. Run pins, release tickets, feed intents and watermarks live under `Recovery/deployment` in the trusted store. Preserve both locations together. The Setup panel reads local history and does not certify remote state.
