# Deployment 1

The capability is `deployment/1`. The catalog contract is `void.deployment/1`. The policy selects `deployment/1`. The older `deploy` command stays frozen, and its `workspace-deployment/1` receipts remain historical. Worktree Closure remains permanently retired.

## Owner decision and installation approval

A new runtime starts held. A qualified runtime requires the owner's explicit release, stored only at its own `policies/deployment/owner-release`. This private decision binds the qualified policy revision and the absolute source root. A missing, invalid, linked, misplaced or unreadable decision leaves the hold in place. A new `policies/frozen-capabilities/deployment` entry immediately takes precedence at the next guard. Preserve the original `workspace-deployment` marker separately. Keep the decision out of repositories, packages, templates, project settings and disposable data.

The source reader and updated adapters resolve this decision at the source runtime. Older readers may still report their compiled-in freeze. Inspection reports `held` independently of `canMutate`. A selected GitHub CLI host reports `hostedExecution=github_cli`. Inspection always reports `canMutate=false`. Use the [agent entrypoint](agent.md) for an individually approved operation. Setup can check sign-in and display evidence. Revocation blocks subsequent guarded effects. It cannot retract an effect already dispatched. Reconcile the journal against the destination before resuming.

## Inspection

The source-only command `./operations/bind-local-deployment.ps1 -Id <owner>` previews the registered owner and its entire member set. Use `-Apply` to create the private record at `registry/deployment/<owner>.json` after reviewing the scope. Repeating the operation leaves a matching record unchanged. A changed registration requires review. A workspace member inherits its owner's binding and cannot enroll separately. A standalone project has a single member.

Readers compare the local runtime, owner, roots, member IDs and profile IDs with the resolved installation. A stale or missing record grants nothing. The CLI returns `status=local_bound` when a released installation matches, with `localBinding.ownerId` identifying the responsible scope. Setup shows **Locally bound**. A local binding contains no remote policy, credential, workflow permission, publication authority or approval. The agent host and the separately supported GitHub App provider require their own destination bindings and qualification.

Run `./vaw.ps1 deployment status -RepositoryPath <root>` to enumerate attempts under `.governance/state/deployments/<key>/events`. Use `deployment plan -RepositoryPath <root> -PolicyPath <relative path>` for a read-only graph preview. A request preview requires a policy serialized with `Wire.Bytes` and the SHA-256 of those exact bytes. The status command reports historical presence, chain continuity and recorded outcomes. Only the independent verifier can assert effective recovery. Preserve legacy records in place and inventory outstanding effects before starting any new attempt. No conversion from an unverified legacy receipt is automatic.

## Decision protocol

The [GitHub delivery contract](github.md) describes hosted commit evidence, GitHub identities, background observation, staged promotion and recovery limits. The production worker and transport independently recheck owner and installation authority.

In project mode one independent member is required. In workspace mode include all members and consumers, actual artifact edges and policy-pinned recipes. Each build must cover its declared platform and configuration matrix, tests and exact input digests. Review any CI exemption. The coordinator plans against full source and destination Git object identities. It admits reviewed results, validates hosted checks for each exact input, integrates in dependency order, requalifies each integrated tree and requires an approval specific to the attempt and snapshot before release. Conflicting immutable versions stop execution. A successful return requires release, activation and effective adoption evidence.

The installation supplies the provider and a shared durable store. The caller cannot inject providers in the CLI. A single writer and persistent reservations cover overlapping scopes. The append-only history records the full policy, membership, expected generation, source and integration plans, prior releases, check attempts, effect intents and confirmations. Reconcile a lost response by observing its destination. After a restart use the same attempt and verify its revision under the lease. Keep user checkouts, topic branches and later commits. Recover through scoped compensating commits, verified prior releases and another monotonic generation of the prior approved snapshot. Gate consumer access throughout partial activation. Uncertain effects, conflicts and revoked authority require explicit reconciliation. Never describe a withdrawal as revoking a download.

### Keep a selected stable release in a workspace

A workspace can validate every member while publishing only the changed packages. Append `retainRelease` after `ciWait` when present, otherwise after `ciExemption`. The field is optional. Omitting it preserves the previous wire format and all publication checks, even when source and base match.

~~~json
"retainRelease": {
  "id": "1234567",
  "tag": "v1.2.3",
  "version": "1.2.3",
  "commit": "0123456789abcdef0123456789abcdef01234567"
}
~~~

The policy pins the published release ID, stable tag, version and tag commit. The request pins the entire prior snapshot, including the original tree, build proofs, resolved dependencies and asset digests. Use the selected version as the source version. Set the source and base branches to the same branch and the head and base SHA to its current tip. This tip can be ahead of the tag. Both CI phases must use that tip. The package keeps the original tagged commit and all of its verified bytes.

At least one member must publish. A retained member needs explicit CI checks, can depend only on other retained packages and cannot supply a new artifact to a dependent workflow. The coordinator validates its prior proofs, includes it in both graphs and verifies the live release throughout promotion and recovery. It never rebuilds that package, writes Git refs, creates drafts, publishes, submits to a feed or withdraws its release. If an external actor changes a retained release during recovery, consumption stays closed until the original release is verified again.

## CI wait policy

Every required check must pass on the exact candidate and again on the integrated commit. A member may append a complete `ciWait` object after `ciExemption`. Omission preserves existing policy bytes and selects these defaults, expressed in seconds.

~~~json
{
  "progressSeconds": 1800,
  "warningSeconds": 3600,
  "missingSeconds": 900,
  "queueSeconds": 21600,
  "runSeconds": 21600,
  "unavailableSeconds": 900
}
~~~

Use whole seconds from 1 through 86400. Progress must precede the warning, and the warning must be no later than the execution budget. Preview reports effective values in `ciWaitByMember`. Changing an override changes the policy digest and requires a new request.

GitHub can omit a downstream job from its job list while prerequisite jobs run.
For an admitted workflow with a verified run ID, attempt, inputs and timestamp,
the host applies the queue or execution limit to that wait. The journal records
`workflow_queued` or `workflow_running` separately from observed check results.
Only a verified job and its check can pass the gate. A completed workflow without
the required job, an absent workflow or a previously visible job that disappears
uses the missing-result window. A new observation cannot renew the same deadline.

The trusted host may call `WaitForCiAsync` after an execution returns `CI_PENDING`. It releases the writer between observations, honors the saved next poll, and resumes only the same request and journal revision. Cancellation stops local monitoring and leaves the remote job alone. A restarted host can continue the wait. The status reader only displays recorded evidence.

| Observation | Coordinator response |
| --- | --- |
| Check absent, job queued, job running or transient provider outage | Save `CI_PENDING` with per-check clocks, a reason and the next poll. Report progress at 30 minutes and a warning at one hour with the default thresholds. |
| Missing check or unavailable provider for 15 minutes by default | Stop automatic polling at `CI_ATTENTION`. Inspect the trigger, permissions or provider health and resume the same attempt. |
| Queue or execution reaches its own six-hour budget by default | Pause for inspection. An elapsed deadline cannot prove that a remote job failed. |
| Provider confirms failure, cancellation or timeout | Save `CI_FAILED` and prevent promotion. An explicit retry requires the same pinned inputs, remaining retry budget and fresh run evidence. |

Each phase, retry and check has its own observation history. The provider can supply UTC `queuedAt` and `startedAt` for a run. Otherwise counting starts at the first observation of each state. Queue time never consumes execution time. A missing response or a sibling's retry cannot reset an observed start. The generic `timeoutSeconds` bounds a single cooperative check query. Providers must honor cancellation, map transient errors to `RetryLater` or `TimeoutException`, and keep authority errors distinct. Polling does not consume a retry, merge on partial success, or initiate rollback merely because time passed.

## Qualification boundary

The Windows lab exercises independent bare Git stores and isolated build and baseline clients. The hosting and release providers are simulations under tests. The installed agent host dispatches only approved requests. The earlier offline qualification established no hosted access. External identity, branch protections, provider permissions, release visibility and real rollback require separate qualification and owner authorization. See the [qualification plan](../../docs/deployment-1-plan.md).
