# Build artifact lifecycle

Contract ID: `void.build-artifacts/1`

`build-artifacts/1` exposes `scripts/build-artifacts.ps1` and the
`void-build-artifacts` skill for Codex and Claude. The
[operator guide](../../docs/workspace-cleanup.md) gives the procedure.
The unit of release is one producer's registered, open build or publish
directory. No operation scans for directories to delete.

## Authority and compatibility

- Read the owner's existing [version 2 settings](../../schemas/platform/cleanup-policy-2.schema.json)
  in `report` mode. Keep the settings contract ID `void.workspace-cleanup/2`
  and the existing report fields so Control Center can inspect local records.
  The settings file, private records, seeds, reports and ledger stay local.
- Registration of a typed item requires `releaseBuildOutputs`. Release
  requires the exact parent in that project's `finishOutputRoots` both
  at registration and at completion. Omitted or empty permission grants
  nothing. Never infer a grant from the catalog, a budget, the age of an
  output, a successful build, an adoption or a legacy `delete` setting.
- Retire `workspace-cleanup/2` and both `void-workspace-cleanup` adapters.
  Keep the legacy script for historical `plan` and `identity` queries only.
  There is no sweep command in the new policy. Historical records without
  a registered seed cannot acquire release authority retroactively.

## Registration

`new-item` reserves an unused direct child of a dedicated work root.
Record a producer, task, purpose and stable artifact identity before writing
output. Preserve project budgets, campaign and dependency IDs, fixture keys,
holds and category rules. A hard budget can refuse admission. It cannot
reclaim space. Ordinary scratch and reader registration remain available.

For every `-OutputKind build` or `-OutputKind publish`, require `-SeedPath`
to identify a separate durable [UTF-8 JSON file](../../schemas/platform/build-seed.schema.json)
of at most 1 MiB. Reject missing, blank or non-string values for the following
fields.

| Field | Required value |
| --- | --- |
| `contractId` | `void.build-seed/1` |
| `revision` | Exact source revision for this attempt |
| `command` | Build or publish command including its options |
| `workingDirectory` | Directory in which the producer will run the command |
| `toolchain` | Tools and versions needed by the command |
| `validation` | Intended checks and expected outcome |

Save the recipe with its producer, task, project, output identity, destination
and grant in `build-seeds/<artifactId>.json` beside the seed before returning
`created`. Pin both files by digest. The producer must wait for this result
before building. The snapshot captures declared intent. VAW neither runs
the command nor evaluates whether the recipe can reproduce the output.
Evidence records the observed result separately.

A compile check without a deliverable uses `build -TemporaryOnly`.
Other builds and every publish declare `-FinalPath` outside disposable
storage. Preserve the delivery, original seed and evidence independently
of the temporary directory. Never embed credentials in a recipe.

## Consumers and outcomes

- Declare each reader with `use` before accessing the item. Wait for the
  reader and its subprocesses to finish before `release`. A dependency
  reference is insufficient to protect a reader. A claimed item refuses
  admission of new readers.
- `close-item` records an outcome without removing any files. A producer
  intending to release typed output must keep the record open for
  `finish-output`. Failed and cancelled attempts remain held for explicit
  review. No age threshold schedules their review or removal. Register each
  retry independently.
- `plan` inventories roots, readers, guards, budgets and usage. Ordinary
  closed items and adoptions await manual review. No timer releases
  output. A preview or report cannot authorize changes or prune receipts.

## Release and interruption

1. Finish validation, save nonempty durable evidence separately from the
   seed and package, and release every reader. Keep the producer, task,
   registered path and output ID unchanged.
2. Preview `finish-output` with the original identity, `-Outcome succeeded`
   and `-EvidencePath`. For a delivery, supply `-ExpectedSha256` from the
   trusted result of this attempt. `package-info` can fingerprint a staged
   file or directory. A temporary-only compile has no delivery digest.
3. Only explicit `finish-output -Apply` may remove an eligible directory.
   Recheck the current policy, exact grant, producer, project, path and
   directory identity, seed, evidence and delivery. Refuse active readers,
   keeps, holds, protected categories, Git conflicts, unsafe links and
   unresolved filesystem checks. Acquire the exclusive claim and repeat
   the guards before removal. No idle wait applies after success.
4. Persist a verification receipt before removing files. Record completed
   removal or a failure. On interruption, preserve the receipt and claim.
   Retry the same operation only with matching proofs, identity and current
   authority. An interrupted release may already have removed some files.
   Never use a replacement directory to complete it.

Keep optional history in the owning local ledger. Ledger events record
observations and confer no authority. Preserve incomplete, failed and
unsynchronized receipts regardless of age. Receipt pruning is an explicit
maintenance operation on completed receipts, separate from release.
