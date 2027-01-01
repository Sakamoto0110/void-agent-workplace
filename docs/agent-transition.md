# Agent behavior during installation transitions

An installation change is normal operational context. Investigate it through
the selected entry and evidence; preserve the original meaning of existing work.

## Read the active selection

From a configured runtime checkout, use PowerShell 7:

```powershell
./operations/installation.ps1
```

The runtime selector `installations/installation.json` points to the canonical
workplace activation. It does not duplicate its revisions or package set.
Use the registration for the requested owner when checking another installation.
Never copy the runtime selector into a workspace. The command reports the
actual root, revisions, workplace, bindings, packages and this guide. It is a
read-only routing observation, not content qualification or acceptance.

The maintenance entry uses its dedicated private binding. Product work resolves
its own project binding through the selected workplace or installed package.
Do not choose a profile by folder name or substitute maintenance for a product.

## Find a local project or workplace by ID

Register a location when initializing or reusing governance:

```powershell
./Activate.ps1 -Type Project -Root $projectRoot -RegisterOnly
./Activate.ps1 -Type Workspace -Root $workspaceRoot
./vaw.ps1 activation list
```

Activation uses the final folder name as the default ID, for example
`My Project` becomes `my-project`. Use `-ActivationId` to choose an ID for a
new registration, including when two folders have the same name. An existing
registration keeps its ID. Activation runs the VAW resolver and returns the
resolved target in the same response. Use `vaw.ps1 activation resolve <id>`
for subsequent lookups.

The index at `registry/activations.json` points to each target's
`.governance/state/activation.json`. That file records the absolute target
and infrastructure roots. A qualified workplace keeps its existing activation
file. `-RegisterOnly` records the standalone project location. Full project
activation also binds the profile and installs the adapters.

Older installations can still select an existing legacy state directory.
The [state resolver](../src/VoidAgent.Filesystem/Storage.ps1) checks each
family independently. It refuses competing state or a setup receipt without
its activation. Stop and inspect the registered paths on a conflict. Never
create a second selector, receipt or registry to work around a missing path.

Both records and their write locks are outside version control. Registration
checks Git tracking and ignore rules in enclosing repositories before writing.
When needed, it adds a repository-relative rule to the local Git excludes.
Profile, workplace, and package references still resolve relative to their
declared roots.

## Manage an installation

Run these from inside the project or workspace, or pass `-Id <id>` from elsewhere.

```powershell
./vaw.ps1 pause            # refuse VAW operations that change anything; skills stay visible
./vaw.ps1 pause -All       # also hide the skills; only the resume skill stays
./vaw.ps1 resume
./vaw.ps1 check            # full read-only verification
./vaw.ps1 uninstall                           # preview
./vaw.ps1 uninstall -IncludeGovernance        # preview permanent removal
./vaw.ps1 relocate -To <new-folder>             # preview a move of the installation's folder
```

Read-only operations keep working while paused. Confirm removal in VAW Setup
under **Installed**. **Uninstall** removes the installation's packages, locator
and owned registry entries and keeps `.governance`. **Permanent uninstall**
also removes that folder after two typed confirmations. See the
[installation lifecycle contract](../contracts/binding/installation-lifecycle.md).

## Activate project adapters

```powershell
./vaw.ps1 activation plan -RepositoryPath $projectRoot
./Activate.ps1 -Type Project -Root $projectRoot
./Activate.ps1 -Type Project -Root $projectRoot -Adapter codex -Capability versioning
```

The read-only preview reports the profile, adapter availability, capability
prerequisites, and the effective capability selection. Omit `-Adapter` to
install all available adapters. Omit `-Capability` to include every capability
that the profile permits and the checkout supports. An explicit capability
selection includes project binding and skill discovery for the installed
commands. When a skill implements several capabilities together, select its
required capabilities together.

A repository with no configured Git remote can use the built-in local profile
or a profile that explicitly allows local binding. A linked worktree also uses
the local profile when its Git remotes have no approved profile or existing
binding. Use `-Local` to explicitly select local activation with a configured
remote. Use `-ProfileId`, `-ProfileRevision`, `-ProfilesPath`, `-BindingsPath`,
or `-RemoteName` to pin the applicable selections. Review an ambiguous or
invalid remote binding before activating through that binding.

When `-ProfilesPath` is omitted, planning and activation look for the selected or
already bound named local profile in the VAW profile registry. If it is absent
there, they look in the project's `.governance/profiles` directory. An existing
binding still pins the profile's ID and revision. Pass `-ProfilesPath` to choose
a specific profile directory.

The packages go under the project's ignored `.governance/state/packages`
by default. To target a native skill discovery directory, pass
`-CodexDestination` or `-ClaudeDestination` with an already ignored
directory inside the checkout. The backend checks the installed catalog
through each selected adapter. It records completed adapters in the local
setup receipt `.governance/state/project-setup.json` and revalidates them
on retry. Resolve each agent's `commandPath` from that receipt.
Use `-ReplaceAdapters` when
changing the capability selection of an installed package. Hosted worktree
delivery and PR following require a separately authorized hosted binding.

Use `vaw.ps1 relocate` to preview a move. Applying or undoing a move is
suspended during stabilization. See the
[installation lifecycle contract](../contracts/binding/installation-lifecycle.md#relocate).
If a project folder was already moved by hand, use `-Relocate` once the previous
activation path is gone. A moved locator supplies its original ID, or the caller
can specify it with `-ActivationId`. This does not apply to a deployed workspace.
Multiple checkouts can use distinct IDs.

## Update an installation

General workspace generation changes and their rollback remain suspended.
`update -Check` reports a requested switch as blocked even when it detects
a newer commit. The separate adapter route supports a clean Windows source
checkout at the selected platform version, with the same workplace, profile
revisions, capabilities and skills. Use **Installations → Check adapters**
for a read-only workspace review, or check directly from PowerShell 7.

### Refresh all workspace adapters

Use the registered workspace ID, which may differ from its workplace definition
ID. Keep the workspace idle for the switch. Close or let active writers finish
without interrupting someone else's work. Run each step separately in the
source checkout. Keep both generation directories and the private plan.

1. Check the source revision, active selection and every native junction.
   Expect one Codex and one Claude package per member. Exit 10 means an
   update is available, 0 means current and 11 means blocked.

   ```powershell
   ./vaw.ps1 update -Id <id> -AdaptersOnly -Check
   ```

2. Use the returned check ID to build the inactive candidate. Review the
   source and target commits, package count, discovery results, warnings,
   and both destinations of every link. Exit 7 requires a fresh check.

   ```powershell
   ./vaw.ps1 update -Id <id> -AdaptersOnly -CheckId <checkId>
   ```

3. With approval for this workspace and the reviewed plan, pass its full
   SHA-256. The source runtime must still be clean at the reviewed commit.
   Check the reported selection and link count, then check again for
   `up_to_date`. Refresh clients that cached old skills.

   ```powershell
   ./vaw.ps1 update -Id <id> -AdaptersOnly -Apply -PlanId <planId>
   ./vaw.ps1 update -Id <id> -AdaptersOnly -Check
   ```

### Recovery and rollback

After an interrupted apply or rollback, leave all writers stopped. The scoped
check identifies the pending plan. Use that same plan to return the entire
workspace to the side selected **before the interrupted operation**.

```powershell
./vaw.ps1 update -Id <id> -AdaptersOnly -Recover -PlanId <planId>
```

To undo the last successful application, use its exact plan separately.

```powershell
./vaw.ps1 update -Id <id> -AdaptersOnly -Rollback -PlanId <planId>
```

A foreign junction, an ordinary skills directory, a different selection or
changed controls require investigation. Preserve the journal and both
inventories. Never force a rebind or delete a journal to clear the pause.
See the [installation contract](../contracts/binding/installation-lifecycle.md#update)
for the transaction boundary and the limits of recovery.

The low-level `./vaw.ps1 installation prepare-update -DestinationRoot <dir>`
remains for workspace activators that run their own qualification recipe. It
writes `prepared-update.json` with the replacement paths, inventory hash and
selection preimage, and leaves the active selection, registry and packages in
service. Pass `-BindingsPath` for a rehearsal registry and `-ProfilesPath` and
`-WorkplacesPath` for updated definitions.

## Fresh and existing sessions

For a fresh session, resolve the selected root and applicable profile, read its
native instructions and work only within the owner's accepted scope.

For a session with older context, preserve pending edits and its original
checkpoint. Compare the current selection with the previously loaded contracts
before continuing. Reload or restart when needed; do not alter a checkpoint's
version, parentage, report identity or evidence to make it compatible.
Ordinary compatible work can continue after reconciliation. A historical workflow
requires its own authorized, validated continuation procedure.

`retained_installation` (exit 12) identifies a copy kept for inspection or
recovery and reports the active root. `maintenance_paused` (exit 13) identifies
an attended transition; preserve work and inspect its evidence. An unconfigured
context (exit 4) does not prove corruption. None of these observations authorizes
automatic registration, a force bind, a second scheduler or repeated repair loops.

## Preservation and boundaries

The [RC2 reader check](release-candidate-2.md) covers the exact pairs
`0.17.0.0` reading `0.16.0.0` and `1.0.0.0` reading `0.17.0.0`. On
`inspection_only`, keep the original reader and selection together.
An inventory check cannot upgrade a package or authorize a database write.
Use the matching runtime for normal operation. A mismatch outside those
pairs requires investigation.

Existing records, identities, dates and original checkpoint pins remain intact.
New selected segments use their declared tracking configuration; other modules
keep their existing owners. Runtime relocation does not adopt all project scopes.
Campaigns stay frozen. Automatic nesting was a preventive risk hypothesis, not
an observed incident; rare long stress/fault/leak checks did not justify parallel
planning and ambiguous finalizer activation. A redesign needs explicit approval.

The original 0.7 backup remains separate from the 0.8 candidate. Recovery restores
a coherent set of runtime/configuration/bindings while retaining newer records
and evidence. A previous project snapshot must not overwrite more recent work.

On a tooling, VAW, binding, record or preservation failure, retain diagnostics
and pause the affected writes while investigating. Continue corrective work only
within the current owner authorization, preserve recovery and rerun the failed
checks. Never silently switch checkouts or relax a failed validation rule.
Unresolved ambiguity is deferred explicitly; it is not fabricated acceptance.
