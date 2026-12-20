# Agent behavior during installation transitions

An installation change is normal operational context. Investigate it through
the selected entry and evidence; preserve the original meaning of existing work.

## Read the active selection

From a configured runtime checkout, use PowerShell 7:

```powershell
./operations/installation.ps1
```

The local `.local/installation.json` points to the canonical workplace activation;
it does not duplicate its revisions or package set. The command reports the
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

The index at `.local/activations.json` points to each target's
`.governance/.local/activation.json`. That file records the absolute target
and infrastructure roots. A qualified workplace keeps its existing activation
file. `-RegisterOnly` records the standalone project location. Full project
activation also binds the profile and installs the adapters.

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
./vaw.ps1 relocate -To <new-folder> -Apply      # move it; requires pause -All
./vaw.ps1 relocate -Undo                        # move it back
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

The packages go under the project's ignored `.governance/.local/packages`
by default. To target a native skill discovery directory, pass
`-CodexDestination` or `-ClaudeDestination` with an already ignored
directory inside the checkout. The backend checks the installed catalog
through each selected adapter. It records completed adapters in the local
setup receipt and revalidates them on retry. Use `-ReplaceAdapters` when
changing the capability selection of an installed package. Hosted worktree
delivery and PR following require a separately authorized hosted binding.

To move a registered project or workspace, use `vaw.ps1 relocate`. It moves the
folder and rewrites the VAW and installation references together. See the
[installation lifecycle contract](../contracts/binding/installation-lifecycle.md#relocate).
If a project folder was already moved by hand, use `-Relocate` once the previous
activation path is gone. A moved locator supplies its original ID, or the caller
can specify it with `-ActivationId`. This does not apply to a deployed workspace.
Multiple checkouts can use distinct IDs.

## Update an installation

Update a workspace installation to the platform version in the source checkout
without uninstalling it. Run from the VAW source checkout:

```powershell
./vaw.ps1 update -Check -Id <id>                 # read-only; prints changes and a checkId
./vaw.ps1 update -Id <id> -CheckId <checkId>     # prepare and qualify a new generation
./vaw.ps1 update -Apply -Id <id>                 # switch; restores the previous selection on failure
./vaw.ps1 rollback -Id <id>                      # return to the generation the last apply replaced
```

Preparation builds every selected package in a new generation under
`.local/deployments` and changes nothing that agents run. A preparation without a
current check code asks for confirmation interactively and is refused
non-interactively unless `-Unchecked` is passed. Apply pins the new workplace
revision in the registries, replaces the selection atomically, moves the native
skill links of the installation to the new packages and verifies the binding.
Apply and rollback refuse a generation that declares a retired capability.
Use a compatible generation for recovery and preserve earlier package archives.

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
