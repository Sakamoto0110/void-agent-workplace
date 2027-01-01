# VAW 0.17 stabilization

The development checkout, selected runtime and installed adapter packages have independent identities. A source build never changes a selected installation. Keep deployed roots and original receipts in place until the owner accepts a separate transition. A product version alone cannot establish that two packages have the same resolver or enforce the same policies.

## Authority and recovery

[The inventory contract](../contracts/storage/layout.json) names the families handled by the offline tool. Directory names are relative to the selected runtime unless a consumer is explicitly identified.

| Location | Owner and contents | Recovery check |
| --- | --- | --- |
| `src/`, `apps/`, `contracts/`, `tests/` | Git owns the implementation, distribution recipe, contracts and fixtures | Build an isolated candidate from an identified revision |
| `tools/` | One installed Setup with its Bridge, shell, backend and portable runtime | Verify the package, client registrations and configured shell together |
| `tools/vaw/deployment/win-x64/` | One agent host selected by `registry/deployment-host/current.json` | Verify the revision and SHA-256. Find the previous pair in `recovery/deployment-host/previous/` |
| `databases/` | Machine router and five buffers | Use the [instance scripts](../tools/databases/README.md) to verify the complete cold set |
| Consumer `.governance/databases/` | One local main database and three buffers per owner | Preserve the local review and verify all bindings before restore |
| `mcp/bridge.sqlite` | Legacy RC1 store before migration | Preserve the cold original through the offline transition |
| Consumer `.governance/mcp/exports/` | Private, filtered history | Never use a filtered export to recover pairing authority |
| `profiles/<id>/` | Private definition, composition and adapter registry with a common identity and revision | Restore all three documents and check the project pointer. Only the two generic templates are distributed |
| `registry/` | Activation index, owner restrictions and local bindings | Check unique locators, member declarations, restrictions and Git remote identities |
| `installations/` | Selection, pinned generations, maintenance state, exposure records and transition journals | Preserve inventory pins and original paths until separately qualified |
| `policies/frozen-capabilities/` | Authoritative capability freezes | Preserve the original retirement ledger, access controls and both markers |
| `recovery/` | Private receipts and references to independently stored backups | Validate an independent restore and retain any unreadable originals |
| Consumer `.governance/profile.json` | Machine-local project ID, profile ID and absolute infrastructure root | Confirm that the named VAW profile exists and matches |
| Consumer `.governance/state/` | Activation locator, private receipt, locks and default standalone adapter packages | Restore together with the corresponding registry and definitions |
| `.local/` | Regenerable cache and disposable tests only | No durable input, registration or freeze belongs here |

Git exclusion only controls publication. It does not establish access rights, retention or recoverability. Preserve the originals under `policies/frozen-capabilities/` across installation transitions. Worktree closure is permanently retired. Only the owner can separately release the deployment hold after validation. This release also suspends destructive sweeps, unattended removal, relocation, general package switching and general rollback. Read-only planning remains available.

The [workspace adapter procedure](agent-transition.md#refresh-all-workspace-adapters)
has a separate check, exact plan and recovery journal. It permits a source
commit refresh with unchanged platform, workplace revision, membership,
profiles and capability selection. The ordinary update and rollback guards
remain in force. The Setup workspace review only inspects this route.

VAW Setup allows an operator to confirm a fresh uninstall plan for the selected
registration. Permanent uninstall additionally requires the exact phrase and
governance path. The runtime checks owner restrictions and revalidates the
reviewed targets before removal. CLI uninstall remains preview-only.

## Resolution and administration

Use `vaw.ps1 activation list` to compare lifecycle registrations with the resolved scopes. Use `vaw.ps1 activation resolve <id>` to inspect one identity. Use `vaw.ps1 check -RepositoryPath <path>` or `vaw.ps1 check -Id <id>` for package and binding checks. A source checkout can inspect an explicitly trusted runtime with `check -InfrastructureRoot <absolute-root>`. Inspection can run the selected adapter's verification scripts. The inspector checks the installed version against its own runtime and keeps all pins unchanged.

A workspace binding verifies the declared Git members and selected manifests. A standalone installation can also record its workspace explicitly during member setup. Directory proximity grants no membership. The selected row identifies both its parent and its package owner. A legacy member lacking a separate registration is visible and can have policies on the workspace index. Review never creates a locator, changes bindings or switches generations. Missing identities remain visible as recovery work. Do not generate new definitions from directory names to repair historical installations.

In **Installed**, click a workspace or use the arrow keys. Search shows a matching child with its workspace. Use **Project policies & skills** to restrict capabilities or hide skills per adapter. A member can add restrictions. Only the source of an inherited restriction can remove it. Changes use a fresh identity and policy token under the index lock. A 0.16 runtime can be inspected by the portable 0.17 host. Its policy controls stay read-only. Installed older packages still use their original code. An entry in a VAW catalog does not demonstrate availability in a running client.

Bridge checks use the same PowerShell resolver for each authorization. Failure or timeout denies access. A client registration, scope switch and member permission are separate controls. A status check must never launch a client, request an invitation or create an empty database. Measure authorization latency with real clients before adoption.

## Offline transition

Use Python 3.11 or later. Provide a private staging parent outside both the source tree and any active checkout. Prefer an independently verified, closed restore. Preserve original permissions and record the receipt fingerprint independently. The tool does not reproduce native ACLs or rewrite embedded paths.

```powershell
python -B scripts/storage-transition.py inventory $restoredRuntime
python -B scripts/storage-transition.py stage $restoredRuntime --family distribution --unit $releaseFolder --output $newReleaseStage
python -B scripts/storage-transition.py stage $restoredRuntime --family bridge --output $newBridgeStage
python -B scripts/storage-transition.py verify $restoredRuntime --output $newBridgeStage
```

Repeat the procedure for registry, individual installation generations and protection evidence. Use a fresh destination each time. Review residual and partially classified folders, including history and checkouts, individually. An incomplete stage has no completed receipt. Preserve it for diagnosis. The SQLite copy uses the database and WAL in a private directory and rebuilds volatile shared memory. An active writer can invalidate an otherwise successful comparison.

Every stage is inactive. Source and candidate fingerprints are checked separately. The reader refuses conflicting active locations. Before any cutover, establish writer quiescence, independent recovery, version and package provenance, profile equivalence, client registration ownership, original permissions and a reversible selection plan. Rehearse interrupted transitions and post-write recovery before moving an authority. No automatic cutover, original removal, branch retirement or client registration is provided.

## Qualification

Run `tests/Recovery/Stabilization.Tests.ps1 -Fixture <new-private-folder>` in PowerShell 7. Run `apps/Vaw.Setup.Tests/scope-smoke.ps1` in STA with that fixture and a release-build Setup assembly. The test constructs the WPF controls without showing the window. Run `python -B tests/Recovery/test_storage_transition.py` for WAL, drift and incomplete-stage cases. These checks exclude real client registration, native visual acceptance and live deployment.

## Reading a selected 0.16 generation

A 0.17.0.0 host can inspect a 0.16.0.0 selection. Setup keeps the current registry,
package owner and revisions. The selector reports both versions. Every review
remains read-only. The [RC2 rehearsal](release-candidate-2.md) separately
checks a 1.0.0.0 reader against a 0.17.0.0 selection. Neither pair grants
access to earlier generations through an intermediate version. Run
`tests/Recovery/Generation.Tests.ps1 -Fixture <new-private-folder>` to exercise
the version and integrity guards. For a workspace, the reader verifies the pinned
inventory digest and manifest hashes before resolving membership. The inspection
path of `vaw.ps1 check` also compares the complete file set. A standalone
installation has a validated adapter receipt with a narrower guarantee.
Inspection returns attention (exit 10) and never runs selected adapters.

A 0.16 reader requires its previous directory layout. Prepare a separate inactive
return tree with the original reader, selectors, registry, project state, package
roots and holds. Independently recover the latest committed database including
WAL transactions into a closed snapshot. Compare its logical contents before
supplying its SHA-256 to the return check. Never derive that expected hash from
the return destination.

```powershell
./scripts/test-generation-return.ps1 -SourceRoot $candidate -ReturnRoot $returnTree -RecoveredDatabaseSha256 $closedSnapshotHash
```

The check compares selected identities, policy, package inventories, standalone
files and protection markers. It refuses a stale database or unsupported policy.
A successful result leaves both trees inactive and grants no switch authority.
Separately verify reader binaries, profile and binding equivalence, database
integrity, native permissions, client quiescence and the original reader's startup
before considering a return. An executable swap alone loses selection discovery.

## Clearing a member policy

A workspace member can have its own restrictions before individual registration.
The last explicit clear removes the member record and, if empty, the map that
held it. Sibling and inherited restrictions remain in effect. Registering a
member with an outstanding policy still requires reconciliation. Reads never
prune old entries. For an older empty record, review the target and save an
empty rule list explicitly with the current policy token.

Run `tests/Recovery/MemberPolicy.Tests.ps1 -Fixture <new-private-folder>` to
exercise the full sequence. Supply `-RuntimeRoot <unpacked-release>/runtime`
to check the published modules. For native qualification, restore all profile
skill sources and route authorities before assembling the first adapter.
Check both installed catalogs, individual and workspace health, and the
consumer entrypoint with its own durable authority selection. Validate native
writes and checkpoint recovery in an isolated view while maintaining all holds.

## Offline maintenance after native writes

These controls cover separate failure modes. A successful check never switches
the active installation or releases the deployment hold.

### Bridge writers

The updated server holds a shared lease for its lifetime. Each Setup or Bridge
SQLite connection also holds a shared lease until disposal. The lease lives at
`mcp/bridge.lock`. The existence of this file says nothing about its lock state.
The server checks the pause both before and after acquiring the lease. It exits
with code 75 before MCP initialization when entry is refused. An existing
maintenance record must be unique, readable and completed. A dedicated Bridge
pause also blocks entry independently of that record.

Dot-source `scripts/bridge-maintenance.ps1` from the controller of a separately
authorized transition. Keep one unique operation ID with its recovery evidence.
`Enter-VawBridgeMaintenance` writes `installations/bridge.pause` before requesting
an exclusive lease. If a reader still holds the lock, keep the pause, drain the
reader and retry with the same ID. A marker alone is insufficient. Hold the
returned stream throughout capture, verification and the transition. On failure
dispose the stream, retain the pause and record the recovery point. Only an
explicit release using the matching live lease and ID through
`Exit-VawBridgeMaintenance` retires the marker. An incomplete marker requires
manual reconciliation.

Existing executables without this protocol require a separate startup barrier.
Inventory every configured executable and alternate entrypoint, close running
processes and prevent those launch paths from starting again across controller
restarts. In a disposable copy, an exact launcher can be parked at a unique
same-directory path after recording its digest. Verify that both role launches
fail, then restore only to an unoccupied original path and recheck the digest.
This covers the tested executable path only. It cannot stop an alternate copy,
a direct DLL invocation, an open Setup or a noncooperating SQLite writer.
Independently obtain write exclusion on the database and sidecars before copying.
Keep the historical packages and both freeze protections in place.

### Private installation maintenance

The portable release includes the maintenance reader. Supply the private records
separately. Keep the repository identity, tracking documents, referenced contracts
and the linked installation test available in the private copy. The packaged
reader alone cannot establish a binding.

The version 2 selector lives at `installations/maintenance/active.json` and binds
a single repository root, profile ID, revision, edition and source receipt digest.
The edition contains the original `source-selection.json`, the byte-identical
`maintenance-package-inventory.json`, `registry/maintenance/bindings.json` and
`packages/vaw-maintenance/{codex,claude}`. Resolve each observed relative name
against its original inventory key without reading the original path. Verify the
source digest against independently retained evidence. Keep the original
selection and deployment intact in the return tree. Never run a package declaring
the retired capability. A second selector is a conflict even with an override.

Run resolve, list, documentation discovery and tracking checks for both adapters
in each isolated generation. Compare outputs after normalizing only the two
known path prefixes. Include conflicting roots, missing files, extra files and
a modified opposite adapter in the negative tests.

### Legacy Windows launch paths

Inventory both executables and both managed assemblies across every historical
release, build tree and configured launcher. An EXE-only check misses direct
managed loading. The disposable Windows exercise uses a private copy of each
regular, single-link file and independently records path, file identity, digest
and full owner, group and DACL data. It first rejects busy files and unexpected
members. A temporary deny rule for file read data and execution persists across
controller exits. Test both role launches and direct managed loading in a new
process. Verify every member before recognizing the hold. A partial operation
stays unqualified. Resume only with the matching receipt and operation identity.

Return the disposable files to their exact original descriptors and verify the
digests and both role handshakes again. This tests startup at known paths only.
Already running processes, other copies, file replacement and changes by a
privileged actor remain separate concerns. Keep independent exclusion on the
database family and prevent new sidecars throughout any authorized transition.
Never apply the laboratory ACL receipt to the originals.

### NTFS preservation

The Windows probe in `tests/Recovery/acl_replay.py` accepts a trusted, hashed
manifest of captured `classes`. Each record contains a `kind` of `dir` or
`file`, a `count` and a Base64 `descriptor` containing the original binary
owner, group and DACL. Use a fresh, private directory on the destination volume.
The probe refuses an owner or group mismatch, sets the DACL on new probes only
and verifies the security descriptor including inheritance flags and ACE order.
Recheck the descriptors independently after closing the process. Preserve
unreadable originals. A per-class probe cannot certify an eventual per-path
restore, SACLs or a different user's effective rights.

### Paired return

1. Use a prequalified inactive 0.16 tree with its own reader, selectors,
   locations, profiles, bindings, freeze records and original package pins.
   Reconcile new project registrations there before projecting changes. Verify
   each absolute path against its own root, plus peer IDs, owners, profile
   bytes and normalized configuration. Keep the complete 0.17 tree.
2. Compare the two trees to their respective trusted checkpoints. The
   `check_delta` helper in `scripts/native_return.py` rejects changes outside
   an explicit file set. Pass decoded, schema-validated registries to
   `project_registry`. It preserves the old locators and transfers only
   compatible controls. Treat any membership, policy or identity mismatch as a
   stop. Never silently clear a rule to force compatibility.
3. Recover the latest committed database from a closed private copy including
   WAL. Compare the complete schema and rows, check integrity and foreign keys,
   and pin the resulting closed database digest independently of the target.
4. Stage both files in the inactive tree. Check destination hashes immediately
   before each atomic replacement. After an interruption accept only the
   confirmed old or expected new hash for each file. A mixed pair stays
   inactive. Repeat the checks and compare effective rules, lifecycle state and
   configuration reviews through both readers before any selector change.
5. Exercise the selector and restart in isolation. A real switch needs a new
   production inventory and independent owner authorization. The native return
   helper covers a narrower set of changes than a general downgrade.

Run `tests/Recovery/BridgeMaintenance.Tests.ps1` with a new `-Fixture`, the
updated `-Bridge` executable and `-SetupAssembly`. Run
`python -I -B tests/Recovery/test_native_return.py` for projection and drift
checks. The earlier mixed-generation preflight remains inspection-only.
