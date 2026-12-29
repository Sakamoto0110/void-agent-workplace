# Workplace binding contract

Contract ID: `void.workplace-binding/2`

A workplace binding treats one folder holding one or more independently
versioned project repositories as a single aligned unit. It builds on
`void.project-binding/1`: every member still has its own remote identity,
profile, project binding, and history. A workplace adds the requirement that its
members agree, and it stops all of them when they do not.

## Definition

A workplace is declared by a versioned definition at
`workplaces/<id>/workplace.json`, validated by
`schemas/platform/workplace.schema.json`:

- `id` and `revision` identify the definition;
- `platformVersion` pins the exact four-component VAW version;
- `profileRevision` pins the one revision every member profile must have; and
- `members` lists one or more `profileId` and `remoteName` pairs, with no fixed
  count. A profile may appear only once.

Member profiles remain separate. A definition names no folder or checkout path.

## Hierarchical governance

`Activate.ps1 -Type Workspace -Root <workspace-root>` initializes `.governance`
at the workspace root, alongside the member repositories. `-Type Project` uses
`.governance` inside the exact project repository root. Both forms reuse an
existing directory. A workspace layout resolves its members without writing
to their repositories. For each member, it reports the existing project
governance path ahead of the workspace governance path in `authorityOrder`.
Ordinary activation also registers a machine-local locator, defaults its ID
to the target directory name, and resolves it through the VAW entrypoint.
`-ActivationId` chooses an explicit ID for a new locator. The
`-ResolveOnly` route leaves local records untouched. Binding and package
selection remain installation operations.

A definition can declare governance for the whole workplace:

```json
"governance": {
  "authority": {
    "policy": "governance/POLICY.md",
    "integration": "governance/INTEGRATION.md"
  },
  "blockedOperations": ["publish"]
}
```

Authority paths are relative to the bound workplace folder and identify files
outside its member repositories. Missing files, directories, and paths through
symbolic links or junctions block alignment as `workspace_authority_invalid`.
Registration checks this before writing either registry. A successful
resolution returns the workspace authority paths, the blocked operation IDs
and the definition hash in `governance`. Definitions without governance retain
their existing binding behavior.

The workplace owns common constraints and cross-project coordination. A
project profile still owns its repository authority and routes. The same role
name can appear at both levels, and both remain separate inputs. Project
authority cannot remove a workspace prerequisite or override a workspace block.
The [execution controller](../execution/controller-contract.md#workplace-governance)
enforces this hierarchy for sessions started with a workplace selection.

## Alignment

Alignment covers exactly the following, and each check compares current files:

1. **Platform version.** The running runtime's version equals `platformVersion`.
2. **Membership.** Immediate child folders containing `.git` are repositories
   of the workplace. The reserved `.governance` directory is workspace metadata
   and is excluded from discovery. Each member must match exactly one repository, through its
   `remoteName` and an identity its profile accepts. Any other repository is
   unexpected, and folders without `.git` are ignored. Deeper folders are not
   searched, so a repository nested below an ordinary folder is not detected.
3. **Profile revision.** Every member profile has revision `profileRevision`, and
   its composition matches that profile and revision.
4. **Capabilities.** Every member composition selects the same `id`/`version`
   pairs. Project-specific skills may differ.
5. **Project bindings.** Every member resolves through project binding with the
   declared profile and pinned revision.
6. **Workspace authority, when declared.** Every shared authority file passes the checks above.
7. **Installed packages, when given.** See below.

Alignment does not cover Git commits, branches, working tree state, product
versions, or dependencies between members. Each repository keeps its own history.

## Local registry

`workplace-bindings.json` lives beside the project `bindings.json` and is validated
by `schemas/platform/workplace-bindings.schema.json`. Each entry pins a workplace
ID and revision to its members' remote names and identities. It stores no folder
or checkout path, so moving or renaming the folder preserves the binding. Project
bindings remain in `bindings.json`, in their existing format.

Resolution finds the entry from the repositories in the given folder. It prefers
an entry whose members are exactly those repositories, and otherwise uses the only
entry sharing at least one of them. Other cases return
`workplace_binding_ambiguous`.

## Registration

Registration names the workplace ID and its exact revision, and it requires the
full alignment above except project bindings, which it creates. A misalignment
returns `workplace_misaligned` and writes nothing. A different existing project or
workplace binding is rejected unless `-Force` is given. A binding on another remote
of a member, or another workplace with the same members, is rejected even with
`-Force`, because it would make later resolution ambiguous.

Project bindings are written first and the workplace entry last. An interrupted
registration therefore leaves `workplace_binding_required`, never a false success,
and repeating it is safe. Changing a workplace revision requires an explicit update.

### Registration by an agent

An agent performs the binding by running the registration script, with no owner
approval, only on `workplace_binding_required`. It must not pass `-Force`. A package
installed with `-WorkplaceId` supplies the workplace ID and revision from its own pin,
and it rejects other values, so the agent neither chooses nor guesses them. A source
checkout has no pin and requires both to be given explicitly.

This is safe because registration only records a state it has verified. It applies
the alignment checks above, and a folder holding other repositories fails them. The
agent then resolves again and reports that it registered.

Everything else stays with the owner: `workplace_misaligned`,
`workplace_binding_ambiguous`, `workplace_revision_mismatch`, a package without a
workplace, a registration that fails, and anything that needs `-Force`. Agents do not
create definitions, and they change one only through the member scripts below. They
do not edit definitions, profiles, registries, or packages to make a workplace pass,
since a definition is what states the alignment being checked.

## Changing members

`scripts/add-workplace-member.ps1` and `scripts/remove-workplace-member.ps1` change a
workplace's members in a VAW source checkout. Installed packages do not include them,
because a package's definition is a fixed copy. An agent runs them only when the owner
asks for that specific addition or removal, never on its own judgment.

Both require `-ExpectedWorkplaceRevision`, so a stale caller is rejected, and both
increment the definition's numeric revision. They verify the resulting state before
writing anything, with the same checks as registration. A misalignment returns
`workplace_misaligned` and a conflict is an error; neither writes. There is no `-Force`.
A machine that has the workplace pinned at another revision must resolve that first.

- **Adding** requires the repository to be in the folder already and its profile to
  exist, at the pinned revision and with the same capabilities. It creates the member's
  project binding.
- **Removing** requires the repository to have left the folder already, or it blocks as
  an undeclared repository. VAW never moves or deletes the folder. The removal also
  retains the member's independent project binding, including when no other workplace
  uses it. `projectBinding` is `kept`, `kept_for_other_workplace`, or `absent`; removal
  never creates an absent binding. The last member cannot be removed.

The project binding of a removed member is left intact. The definition is written before the registry, so an
interruption after that leaves `workplace_revision_mismatch`, which registering the new
revision with `-Force` repairs. The scripts do not commit the changed definition. Other
machines see `workplace_revision_mismatch` until they register the new revision.

Version 2 changes membership removal behavior, not either registry's schema. Existing
records remain readable. Older packages retain version 1 behavior and must be replaced
before using membership operations under this contract.

After a change, every member's package is out of date and blocks when compared. Replace
each one with `-Replace`, and stop passing a removed member's package to `-PackageRoot`.

## Resolution results

| Status | Exit | Meaning |
| --- | --- | --- |
| `workplace_bound` | 0 | Aligned, with every member's routes checked. |
| `workplace_bound_scoped` | 0 | Aligned, with `Common` project compatibility only. |
| `workplace_binding_required` | 4 | No registered workplace matches the folder. |
| `workplace_binding_ambiguous` | 5 | More than one registered workplace matches. |
| `workplace_revision_mismatch` | 6 | The definition revision differs from the pin. |
| `workplace_misaligned` | 9 | One or more `findings` are listed. |

Invalid input, a missing or invalid definition and an ordinary Git repository
selected as a workplace return `error` with exit 1. A [version 2 integration
root](workspace-composition.md) must match its committed declaration, exact
index, worktree bytes, membership and approved product origins. The root has
no product identity. A declaration cannot be used as a standalone binding.

`workplace_misaligned` blocks all work in the workplace, on every member, until the
owner resolves it. It reports every finding rather than stopping at the first. Each
has a `code`, a `message`, and a `profileId` when it concerns one member. There is no
override, and agents must not repair a finding by assumption.

`CompatibilityScope` accepts `All`, the default, and `Common`. It narrows only the
project compatibility check on missing route authority, as in project binding; the
alignment checks always apply. `Routes` selection stays with project binding, because
route IDs belong to one profile.

A successful project resolution lists the registered workplaces containing its
remote in `workplaces`. When it is not empty and the checkout is inside that
workplace's folder, the caller must also resolve the folder. Project resolution
cannot do this itself: the registry stores no paths, and the same remote may also be
checked out elsewhere as a standalone project.

## Installed packages

`-WorkplaceId` at installation bundles the definition and all member profiles into
the package runtime and records `workplace` in `void-package.json`. A package without
it cannot resolve the workplace. Installation refuses a misaligned definition or a
profile that is not a member.

`bind-workplace.ps1` records the absolute VAW source, installed command roots,
entrypoints, and selected registry for every member package. Each package
publishes its generated contract in `project-binding/activation.md`. Installed
workplace commands use the recorded registry when `-BindingsPath` is omitted.
`bind-workplace.ps1` reuses a package when the identity and activation paths
match. A package with missing or different activation paths requires `-Replace`.

`-Replace` swaps an existing package for a new one at the same destination. It requires
a valid package for the same agent and profile, and `-WorkplaceId` when that package
belongs to a workplace. Only paths its manifest declares are replaced, and any other
path in the way is refused. A failed replacement restores the previous package.

Package roots are given explicitly through `-PackageRoot`, and `packages.checked`
reports whether any were. Each given `void-package.json` must be valid and match a
member's profile, `profileRevision`, `platformVersion`, and capabilities, plus the
workplace when it records one. Every agent present among the given packages must
have exactly one package per member. Packages that were not given are not checked,
so `packages.checked: false` makes no claim about them.

Binding establishes identity and alignment only. It grants no authority to edit
source, commit, push, publish, deploy, change visibility, or contact an external
service. This is not a generic runtime write barrier: the block applies to callers
that follow this contract.
