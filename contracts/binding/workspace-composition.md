# Workspace composition

Contract ID `void.workspace-composition/1` · [Plan](../../docs/workspace-composition-plan.md) · [Command](../../scripts/workspace-composition.ps1)

A composition restores **how to open independent sources together**. An
installation supplies governance. A [baseline](../../docs/baseline.md)
selects compatible products. Publishing needs its own
[approval](../deployment/deployment.md). Preparing a solution changes none
of those decisions.

## Who owns each input

Keep an independent definition repository beside the non-Git workspace
directory. Each member keeps its Git root, history, branches and remotes.
A standalone checkout with the same name cannot join by name. A fifth Git
child changes [discovery](workplace-binding-contract.md). Keep the definition
outside the workspace, outside every member and outside the private governance
repository.

Start with an empty Git index. Review the content and provenance of each
file. A v1 tree contains exactly five regular files. Each file is at most
256 KiB. Verify the actual tree and ZIP against the checked-out bytes, including
the readme and attributes. Never copy an installation or depend on its
`.git/info/exclude`. A local commit alone does not make a revision available
to other machines.

| Authored path | Meaning |
| --- | --- |
| `.gitattributes` | `* -text` keeps digests stable across Windows checkout settings. |
| `README.md` | Human instructions for obtaining authorized sources, external packages and tools. Review for private details. |
| `workplace.json` | Existing version 1 contract, the sole editable membership list. Join by `profileId` and use `origin`. Governance locators declare where an installed owner supplies instructions. |
| `composition.json` | Version 1 locators, exact pins, typed edges and independent package claims. |
| `recipes/solution.json` | Version 1 descriptions of managed projects, native targets, filters and package selectors. |

In an installed workspace, compare the reviewed workplace bytes with the
active projection and resolve each member again through the binding, registry
and adapters. An older historical commit never wins over a live registration.
Stop on disagreement. Use the owner's supported installation transition to
change a projection. Preserve the prior history. Fresh preparation never
copies those files or registers a machine.

Keep machine identifiers, access decisions, application settings, local
paths, evidence, personal attachments, credentials, caches, worktrees,
binaries, generated solutions and databases out of the five files.
Review the **whole repository history** independently before any publication.
The reader checks the selected tree and archive. It cannot approve the
meaning of prose, the trustworthiness of a remote or the contents of older
commits.

## Version 1 fields

The [definition reader](../../src/VoidAgent.Composition/Definition.ps1)
implements the field checks. Write JSON in UTF-8 without a byte order mark.
Use forward slashes in relative paths. Compute lowercase SHA-256 on the
actual bytes. Review and commit changes to a recipe or projection together
with the corresponding digest.

- `schemaVersion` is the integer 1. `workplaceSha256` and `recipeSha256`
  bind the reviewed declaration and solution recipe.
- `sources[]` resolves every member exactly once with `id` equal to its
  profile key, a single `folder`, a credential-free HTTPS Git
  `repository` ending in `.git` and the full SHA-1 `commit`. An ID, folder or
  origin cannot select two owners. Use unique Windows-safe names.
- `dependencies[]` has `consumer`, `requires` and `kind`. A `build` edge
  places the requirement first. Reject a build cycle. A `documentation`
  edge describes navigation and may form a cycle. Neither grants access.
- `packages[]` has a consumer-scoped `id`, a member `consumer`, a relative
  `manifest` under `SDKs/` and its `sha256`. Pin separate package revisions
  in separate directories. Conflicting digests at one physical location
  cannot be resolved by priority. File maps and path/digest arrays are
  supported. Verify each declared payload, profile and graph digest.
- Optional `consumerInputs` maps a manifest filename to a tracked relative
  source in the consuming member when the manifest records an authored
  input. Never search other projects for a missing file. Optional
  `selector` points at the member's SDK baseline. Resolve the version and
  SDK/catalog prefixes, then verify both full identities. Development
  reports divergence. Qualified mode rejects divergence.

The [solution planner](../../scripts/composition/Solutions.ps1) accepts a
solution `name`, `configurations`, `requiredFiles`, `managed` and `native`
arrays. Managed entries give a member, logical folder and project or
solution source. Native entries give a member, folder, primary target,
declarations keyed by CMake file and options. Optional groups, dependencies,
source subdirectories, test ranges, catalog digests and approved SDK properties
describe the integration. Review target declarations on changes. The planner
reads supported CMake forms and direct MSBuild project references. It does
not evaluate a complete native build or a restore graph.

## Use the existing checkouts or provision a new machine

Use PowerShell 7.5+ on Windows, Git, Visual Studio 2026 with x64 C++,
MSBuild and CMake 4.2+, Python 3 and the .NET SDK required by the members.
Supply the authorized absolute workspace and definition paths and the full
reviewed definition commit. The workspace directory must already exist.

```powershell
$run = @{
    Root = $workspace
    DefinitionRoot = $repository
    Revision = $reviewedCommit
    Mode = 'qualified'
}
$command = './scripts/workspace-composition.ps1'
& $command @run -Action inspect
```

Inspect is offline and reads the exact source selection without consulting
a registration. If independent sources are missing on a fresh machine,
obtain explicit access first. Only then run
`& $command @run -Action acquire -SourceBytes $approvedBytes`. This is the
only network action. It stages a shallow detached checkout for each missing
member, rejects tracked links and submodules and moves a checked stage into
an absent destination. A member must be available by exact commit from its
origin or already present with the expected origin. Never substitute the
branch tip. Reuse existing checkouts without switching, resetting or cleaning
them. Download sampling and free-space checks bound growth but cannot impose
a hard OS quota. On failure retain completed members and inspect the reported
disposable stage. A retry starts missing members afresh.

Provision required external SDKs from their approved distributions. Supply
the required tool versions. Leave local settings and secrets on their owner
machine. Set `Mode` to `development` only for work in progress. It reports
drift and still checks origins and package contents. Qualified preparation
requires a clean working tree and every reviewed pin. This qualifies the
integration inputs only.

```powershell
$review = & $command @run -Action preview
$review | Format-List
$review.Members
$review.Packages
# After reviewing the exact plan
$result = & $command @run -Action prepare -PlanId $review.PlanId
$result | Select-Object State, OperationId, Solution, Filter
& $command @run -Action verify
```

Check the solution path in the result. Fresh preparations use `Integration/`.
Installed workspaces use `.governance/state/composition/current/`. The
legacy solution and filters stay in place. When needed, supply the returned
`SdkProperties` in the IDE process environment. Both the full solution and
the daily filter reference local project files. Opening and listing a
solution are separate from testing a product. Never build from a preview.
Before compilation, [register the build and its seed](../cleanup/build-artifacts.md)
and set `CompositionBuildRoot` to its existing absolute output directory.
The generated native wrappers check that location. They cannot grant or
verify the producer's authorization.

## Recovery

A plan binds roots, revision, mode, output budget, member identities, local
authority, tools, solution inputs, packages, output bytes and existing file
identities. The default output budget is 16 MiB. Preparation rechecks these
observations around the write. Repeating the preview and prepare sequence
on identical inputs returns `unchanged` without another journal. A different
file at an output path requires review. Restore the previous operation before
changing its generated bytes.

On an interruption preserve the private journal under
`.governance/state/composition/transactions/`. The next preparation reports
the exact pending ID. When all readers have finished, recover that operation
with its own workspace root and ID.

```powershell
& $command -Action restore -Root $workspace -OperationId $operation
```

The journal covers only generated integration files. It cannot uninstall a
product, remove acquired repositories, edit a branch or release a shared SDK.
A prepublication stage has no live changes. A published, unfinished journal
blocks additional writers. Undo checks file and directory identities and
digests, leaves unrelated children intact and reports unresolved conflicts.
Review unexpected edits before retrying. Individual replacements are atomic.
Other programs can see a partial set until verification completes.
