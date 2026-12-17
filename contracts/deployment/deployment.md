# Deployment 1

The capability is `deployment/1`. The catalog contract is `void.deployment/1`. The policy selects `deployment/1`. Existing `workspace-deployment/1` receipts remain historical. Both identifiers are subject to an unconditional owner hold. No live provider, policy switch, agent adapter, missing marker or legacy alias grants delivery authority. Worktree Closure remains permanently retired.

## Inspection

Run `./vaw.ps1 deployment status -RepositoryPath <root>` to enumerate attempts under `.governance/state/deployments/<key>/events`. Use `deployment plan -RepositoryPath <root> -PolicyPath <relative path>` for a read-only graph preview. A request preview requires a policy serialized with `Wire.Bytes` and the SHA-256 of those exact bytes. The status command reports historical presence, chain continuity and recorded outcomes. Only the independent verifier can assert effective recovery. Preserve legacy records in place and inventory outstanding effects before starting any new attempt. No conversion from an unverified legacy receipt is automatic.

## Decision protocol

In project mode one independent member is required. In workspace mode include all members and consumers, actual artifact edges and policy-pinned recipes. Each build must cover its declared platform and configuration matrix, tests and exact input digests. Review any CI exemption. The coordinator plans against full source and destination Git object identities. It admits reviewed results, validates hosted checks for each exact input, integrates in dependency order, requalifies each integrated tree and requires an approval specific to the attempt and snapshot before release. Conflicting immutable versions stop execution. A successful return requires release, activation and effective adoption evidence.

The installation supplies the provider and a shared durable store. The caller cannot inject providers in the CLI. A single writer and persistent reservations cover overlapping scopes. The append-only history records the full policy, membership, expected generation, source and integration plans, prior releases, check attempts, effect intents and confirmations. Reconcile a lost response by observing its destination. After a restart use the same attempt and verify its revision under the lease. Keep user checkouts, topic branches and later commits. Recover through scoped compensating commits, verified prior releases and another monotonic generation of the prior approved snapshot. Gate consumer access throughout partial activation. Uncertain effects, conflicts and revoked authority require explicit reconciliation. Never describe a withdrawal as revoking a download.

## Qualification boundary

The Windows lab exercises independent bare Git stores and isolated build and baseline clients. The hosting and release providers are simulations under tests. The runtime exposes inspection only. External identity, branch protections, provider permissions, release visibility and real rollback require separate qualification and owner authorization. See the [qualification plan](../../docs/deployment-1-plan.md).
