---
name: project-binding
description: Identify the bound project or workplace and discover available skills; load instructions only for the current task or an explicit skill request.
---

# Discover project skills

For an installed package, read `activation.md` next to this skill when present.
It records the absolute VAW command and resolver paths for this installation.
The installed commands use the registry recorded by activation when one is pinned.

Locate the command entrypoints before resolving the project. Set
`$skillDirectory` to the directory containing this SKILL.md (the catalog's
`path`, not the current working directory). In an installed package, scripts
live inside this skill directory. In the source checkout, they live at the VAW
root, four directories above `adapters/claude/skills/project-binding`:

```powershell
$installedResolver = Join-Path $skillDirectory 'scripts/resolve-project-binding.ps1'
$vawCommandRoot = if (Test-Path -LiteralPath $installedResolver -PathType Leaf) {
    $skillDirectory
} else {
    [IO.Path]::GetFullPath((Join-Path $skillDirectory '../../../..'))
}
$resolver = Join-Path $vawCommandRoot 'scripts/resolve-project-binding.ps1'
$catalog = Join-Path $vawCommandRoot 'vaw.ps1'
foreach ($entrypoint in @($resolver, $catalog)) {
    if (-not (Test-Path -LiteralPath $entrypoint -PathType Leaf)) {
        throw "VAW bootstrap entrypoint is missing: $entrypoint"
    }
}
```

Use PowerShell 7. Reuse the current PowerShell 7 host; if another shell must
launch it, resolve `pwsh` through PATH rather than assuming a Program Files
installation. `adapters/shared/project-binding` contains packaging templates,
not a runnable installed package; do not run its resolver directly or create
missing runtime files beside it.

Resolve with `& $resolver -RepositoryPath <repository-root>
-CompatibilityScope Common`; pass the supplied `-BindingsPath` when present.
Use this same resolved script for subsequent route checks. Forward an explicit
`-ProfilesPath` only for a source checkout; installed discovery uses its pinned profile.
Require `bound_scoped` with `compatibility.scope` equal to `common`, report
failures as returned, and keep the exact profile revision. Do not repair bindings or
change remotes by assumption.

A workplace is a folder of independent project repositories that must stay aligned.
Resolve it with `& (Join-Path $vawCommandRoot 'scripts/resolve-workplace-binding.ps1')
-WorkplacePath <folder>` when the task covers that folder, or when a project result lists `workplaces` and its
checkout is inside that workplace's folder. Require `workplace_bound`, or
`workplace_bound_scoped` with `-CompatibilityScope Common`.

On `workplace_binding_required`, register the folder yourself: run
`& (Join-Path $vawCommandRoot 'scripts/register-workplace-binding.ps1')
-WorkplacePath <folder>` without `-Force`,
with the same `-BindingsPath` and `-CompatibilityScope`. An installed package takes
the workplace and revision from its own pin, so do not supply or guess them. A source
checkout has no pin: only continue if the owner gave you `-WorkplaceId` and
`-WorkplaceRevision`. Require `registered` or `already_bound`, resolve again, and tell
the user you registered the workplace.

Every other result blocks work on every member. That includes
`workplace_misaligned`, `workplace_binding_ambiguous`,
`workplace_revision_mismatch`, a package without a workplace, and any registration
that fails or asks for `-Force`. Report each entry in `findings`, or the `message`, as
returned and leave the decision to the owner. Running the registration script is
allowed. Using `-Force`, or editing profiles, definitions, registries, or packages
to make a workplace pass, is not. Pass the package root of every member through
`-PackageRoot` (an array in PowerShell) to include installed packages;
`packages.checked: false` means they were not compared. A workplace does not replace
the steps below: each member keeps its own routes, authority, and project rules.

Change a workplace's members only when the owner asks for that specific addition or
removal, from a VAW source checkout. Run `& (Join-Path $vawCommandRoot
'scripts/add-workplace-member.ps1')` or `& (Join-Path $vawCommandRoot
'scripts/remove-workplace-member.ps1')` with `-WorkplacePath`, `-WorkplaceId`,
`-ExpectedWorkplaceRevision`, and `-ProfileId`, plus `-RemoteName` to add. Installed
packages do not include these scripts: if you only have a package, stop and say so.
Adding needs the repository already in the folder, and removing needs it already out;
never move or delete a project folder yourself to satisfy this. Removal retains
that project's independent binding on this machine. On `workplace_misaligned` or an error, stop
and report it. Otherwise report the new revision, that the changed definition is not
committed, and that each member's package needs reinstalling with `-Replace`.

Use the returned authority routes to find the project's common working
agreements and task-specific sources. Project rules remain applicable even
when no specialized skill is needed.

Before task operations, select every applicable route from the returned routing
metadata. Resolve again with `-CompatibilityScope Routes -RouteId <route-id>`
(pass an array of IDs in PowerShell when several routes apply), or use the
default All check. Require scoped success for the complete selection, or `bound`
for All. A missing unselected route does not block discovery; a missing selected
route or common prerequisite blocks dependent work. If route selection is
unclear, clarify the scope or use All; do not silently omit an applicable route.
Recheck when relevant files or the task scope change. Compatibility never grants
mutation authority, and this procedure is not a generic runtime write barrier.

During initialization, import, or bootstrap, inspect existing project settings
and common working agreements first. Reuse explicit owner choices. Ask only
for missing or ambiguous settings needed by the current task, grouping related
questions; detected facts may inform suggestions, but defaults remain pending
until the owner accepts them. Record accepted answers in the existing project
configuration or common working-agreement document, then reuse them in later
sessions. Continue independent work while an answer is pending. Configuring a
capability does not require loading its skill.

Run `& $catalog skills list -Agent claude -RepositoryPath <repository-root>`
with the same `-BindingsPath` to see names and descriptions. Source discovery
requires the explicit agent. Installed discovery accepts that matching agent
and checks the package inventory mechanically; do not read every registry,
skill, or contract to construct a manual checklist.

A partial catalog reports unavailable entries explicitly. Use unaffected entries
when relevant; do not treat an omitted, unavailable skill as absent from the
configuration. Inspection may report missing dependency files while returning
instructions. Resolve prerequisites needed by an operation before that operation;
successful inspection does not authorize or validate execution.

When a description applies to the task, or the user names a skill, run
`& $catalog skills show <name> -Agent claude -RepositoryPath <repository-root>` with the same
binding arguments. Read that skill's instructions before performing its
operations. The result includes declared contract and schema paths; read the
ones required by the requested operation and follow its relevant references.
For example, a durable handoff needs its record contract before writing or
consuming the record. Unrelated skills and their contracts stay unloaded.

Reuse instructions already available in the current session when still valid
for the active source or package. This entry skill need not load itself again.
If no description clearly applies, inspect the most relevant skill or clarify
the task; do not load the whole catalog. Explicitly requested unavailable skills
must be reported as unavailable, rather than silently replaced.

Before creating a separate folder, clone, worktree, or build tree to validate or
test, load `void-validation-workspace` when the catalog lists it.
Record the purpose, owner, and exit condition before creating an additional
worktree. Keep worktree closure and branch retirement separate decisions.

Before an agent-run build or publish creates disposable intermediates, load
`void-build-artifacts` when listed. Register the durable seed before starting
the build. Release only the validated output after its last consumer exits.

For a deployment request, use the bound `vaw.ps1 deployment status` and
`vaw.ps1 deployment auth` commands. Read `contracts/deployment/agent.md` at
the source runtime named in `runtime.json`. Prepare the entire owner scope
and pause for the owner's approval of the displayed digest. Keep the legacy
`deploy` route frozen. Never issue an approval on your own.

Catalog discovery neither executes a skill nor authorizes its operations.
Apply a capability's restrictions when using it, including frozen status.
Do not claim a full platform audit or compliance proof from catalog discovery.
