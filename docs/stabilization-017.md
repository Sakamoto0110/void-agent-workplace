# VAW 0.17 stabilization

The development checkout, selected runtime and installed adapter packages have independent identities. A source build never changes a selected installation. Keep deployed roots and original receipts in place until the owner accepts a separate transition. A product version alone cannot establish that two packages have the same resolver or enforce the same policies.

## Authority and recovery

[The inventory contract](../contracts/storage/layout.json) names the families handled by the offline tool. Directory names are relative to the selected runtime unless a consumer is explicitly identified.

| Location | Owner and contents | Recovery check |
| --- | --- | --- |
| `src/`, `apps/`, `contracts/`, `tests/` | Git owns the implementation, distribution recipe, contracts and fixtures | Build an isolated candidate from an identified revision |
| `tools/vaw/windows-x64/` | Each published directory contains one portable UI, Bridge, shell and private runtime | Rebuild or restore that release and verify launcher, runtime and client role separately |
| `mcp/bridge.sqlite` | The Bridge owns SQLite, retention and the WAL family | Capture committed frames, verify integrity and foreign keys and rehearse a restore without clients |
| `mcp/exports/` | Private, filtered history | Never use a filtered export to recover pairing authority |
| `profiles/<id>/` | Private definition, composition and adapter registry with a common identity and revision | Restore all three documents and check the project pointer. Only the two generic templates are distributed |
| `registry/` | Activation index, owner restrictions and local bindings | Check unique locators, member declarations, restrictions and Git remote identities |
| `installations/` | Selection, pinned generations, maintenance state, exposure records and transition journals | Preserve inventory pins and original paths until separately qualified |
| `policies/` | Additional durable freeze markers | Keep the original retirement ledger, ACLs and both legacy markers |
| `recovery/` | Private receipts and references to independently stored backups | Validate an independent restore and retain any unreadable originals |
| Consumer `.governance/profile.json` | Machine-local project ID, profile ID and absolute infrastructure root | Confirm that the named VAW profile exists and matches |
| Consumer `.governance/state/` | Activation locator, private receipt, locks and default standalone adapter packages | Restore together with the corresponding registry and definitions |
| `.local/` | Regenerable cache and disposable tests on new roots | Existing durable content remains protected until each family has been reconciled |

Git exclusion only controls publication. It does not establish access rights, retention or recoverability. Do not sweep historical roots. Existing `.local/frozen-capabilities/worktree-closure`, its retirement ledger and `.local/frozen-capabilities/workspace-deployment` must survive every transition. The retirement is permanent. Only the owner can separately release the deployment hold after validation. This release also suspends destructive sweeps, uninstall, purge, relocation, package switching and rollback. Read-only planning remains available.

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
remains read-only. No other cross-version pair is qualified. Run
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
