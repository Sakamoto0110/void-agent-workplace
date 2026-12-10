# VAW 0.8 adoption

This change starts from platform `0.7.0.0`, commit
`9a9cc2fa529328d8b8db6f6ebb97cab5ae287a1e`. The development copy includes the
entire original folder, including `projects`. Copying a consumer installation
does not activate it or prove that it is qualified for the new runtime.

## Current production selection

Resolve the actual selection with `operations/installation.ps1` when a local
installation context is configured. The canonical workplace activation owns
the selected runtime root, profile/workplace revision, package set and receipts.
A version quoted in an old guide or evidence file is not the current selector.

The earlier 14/11/2026 cutover selected platform 0.8.0.0 at VAW-0.8.0 with
revision 7 and editorial1 packages. Canonical-root adoption is separately
authorized work tracked by VAW-OPS-R003. Its real completion is recorded only
after the actual-root checks pass. Product repositories remain at their original
locations. The clean 0.7 installation on the D drive is retained for recovery.

The [transition guide](agent-transition.md) explains retained copies, paused
writers, old session contexts and explicit scope adoption. Qualification receipts
describe the paths and content actually tested. Preserve their original evidence;
new locations receive new receipts rather than rewritten old provenance.

## Native installation maintenance

The installation-maintenance scope has its own `vaw-maintenance` profile and private
binding registry. It is independent of the four Pixie member profiles and uses two
dedicated packages, one per agent. Do not add this shared Git remote identity to
the default machine registry: the retained old checkout has the same identity.
The maintenance entrypoint pins this installation and verifies its selected package,
private binding and profile-derived tracking configuration before native discovery.

From the selected VAW repository root, use PowerShell 7:

```powershell
./operations/maintenance.ps1 -Action resolve -Agent codex
./operations/maintenance.ps1 -Action list -Agent codex
./operations/maintenance.ps1 -Action show -Name void-documentation -Agent codex
./operations/maintenance.ps1 -Action check-docs -Agent codex
```

Use `-Agent claude` for the other selected adapter. These calls invoke the native
package commands using the real maintenance binding. Tracking configuration and
guide are exposed through the resolved profile's authority routes. The maintenance
selection lives at `.local/maintenance/active.json`; the canonical workplace
activation receipt links to it without changing Pixie membership or registry pins.
The scope is `operations/tracking/installation-maintenance`. Existing product
planning keeps its existing owners. Events has a separately selected scope; further
expansion requires its own explicit scope and validation.

The following stages describe the general qualified transition procedure. A future
transition still needs its own authorization; the completed cutover is not blanket
permission to switch other installations or resume historical workflows.

## Delivery stages

1. Specify planning, tracking records, preservation, examples and campaign rationale.
2. Implement bounded structural checks, native instructions and independent
   project-binding retention on workplace removal.
3. Validate synthetic behavior, old records and self-contained packages.
4. Inventory the selected actual profiles, definitions, registries, packages,
   records, active sessions and shared-binding dependencies.
5. Prepare target packages and test the complete set with isolated registries.
6. Switch the selected bindings and packages only after the previous checks pass.
7. Verify the active set and retain the old environment for recovery.

The workflow preserves one planning hierarchy. HISTORY becomes the default new
closure owner. Existing standalone closure records remain intact and readable.
Leaving a workplace will retain its independent project binding. Campaigns
remain frozen. Contracts and code are written in English.

## Preservation and compatibility

Keep every original record's bytes during migration, including workflow and
checkpoint records. Preserve provenance, identifiers, timestamps, old schemas,
evidence and links. A later append must not rewrite earlier entries. Never
fabricate missing minute precision or parentage for legacy material.

Retain original profile schemas and old readers outside active skill discovery.
Historical read compatibility is different from permission to resume an old
workflow. Complete active work under the original environment or retain its
pause. Cross-version continuation needs its own validated procedure; never edit
checkpoint pins to make it appear compatible.

## Binding and package transition

Inventory exact source and target values for platform, capabilities, contracts,
profiles and workplace definitions. Their version axes are independent. Preserve
remote identity and profile identity, and leave unrelated registry entries alone.
Current workplace alignment still requires the declared common profile revision
and capability selection; this upgrade does not silently relax those rules.

Use [workplace update preparation](agent-transition.md#update-an-installation)
to regenerate every selected agent/member package in its final generation
directory with the active registry pin. Validate all package roots together
using an isolated registry for the rehearsal. Bindings do not store checkout
paths, so copies of one remote can share the same machine-local entry.

The existing bind-workplace wrapper does not send `-Force`. Revision replacements
therefore require an explicit mapped registration step before package replacement.
Its operation is not a transaction over the entire workplace. Package replacement
can recover one package on an ordinary exception; that does not promise recovery
of a whole interrupted migration.

At cutover, quiesce affected writers and compare the inventory hashes again.
Qualification must capture source, test scripts, derived profiles, workplace
definitions, policy and the selected consumer scope before running checks.
Capture each built package's complete file inventory before its installed
behavior checks. Compare inventories afterward, including additions/removals,
and bind command results and log hashes to those exact inventories. Reject
stale tests or changed packages/configuration before selecting them. Include a
negative installed checker probe; discovery alone does not test validation.
The package alignment field `packages.checked` is not a content-integrity claim.

Refresh inventory, mapping and backups if they changed. Switch one explicitly
selected workplace, or its explicitly selected connected set of shared bindings.
Verify every project, workplace, package and original-record hash before resuming
normal writes. A partial result is not a successful adoption.

## Recovery

Keep before/after values for each changed artifact. Restore only artifacts that
still match the migration's recorded outputs; never blindly restore an entire
shared registry. Preserve unrelated changes, extra files and any new records.
Retain the new reader too when post-cutover records require it. If compatibility
does not allow returning to the old runtime, stop or recover forward instead of
discarding new work. Removing old packages, schemas or backups is separate work.

## Current boundary

The platform includes the opt-in tracking checker and native instructions.
The project-binding capability is version 2, with workplace contract version 2;
the registry schemas remain version 1. Documentation tracking is a new version 1
capability. Platform version is 0.8.0.0.

Qualified receipts describe their exact generation, source, package set and
validation boundary. The source qualification is superseded when an authorized
source document changes; the earlier receipt and source preimage remain historical
evidence. Current active-selection metadata identifies the applicable receipt.
The maintenance route does not expand adoption into Pixie. Existing consumer
documentation remains legacy until its owner selects a new-format segment;
package selection never rewrites historical records or establishes product acceptance.
