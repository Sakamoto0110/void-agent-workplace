# Workspace composition

Contract IDs `void.workspace-composition/2` and legacy `void.workspace-composition/1` · [Plan](../../docs/workspace-composition-plan.md) · [Command](../../scripts/workspace-composition.ps1)

A composition restores **how to open independent sources together**. An
installation supplies governance. A [baseline](../../docs/baseline.md)
selects compatible products. Publishing needs its own
[approval](../deployment/deployment.md). Preparing a solution changes none
of those decisions.

## Who owns each input

Version 2 keeps the integration history at the root of the workspace.
Each product retains its own Git directory, branches and remotes. Root Git
has no product permissions. A v2 declaration requires `schemaVersion: 2`
and `layout: "workspace-root"` in composition.json. The sole membership
file is still workplace.json. A legacy v1 definition remains in a separate
repository beside a non-Git workspace until explicitly converted.

Review content and provenance before publishing. A v1 tree contains exactly
five regular files. Version 2 adds the generated `.gitignore` and
`Bootstrap.ps1`. A workspace may add a root `LICENSE`, the complete
[shared documentation set](#shared-documentation), or both. This gives
seven or eight files without shared records and sixteen or seventeen with them.
The ignore list excludes all other paths by default,
including private governance, independent member sources, worktrees and
build outputs. Check each member's own exclusions separately. Each file is at most
256 KiB. Verify the actual tree and ZIP against the checked-out bytes, including
the readme and attributes. Never copy an installation or depend on its
`.git/info/exclude`. A local commit alone does not make a revision available
to other machines.

| Authored path | Meaning |
| --- | --- |
| `.gitattributes` | `* -text` keeps digests stable across Windows checkout settings. |
| `README.md` | Human instructions for obtaining authorized sources, external packages and tools. Review for private details. |
| `LICENSE` | Optional UTF-8 text at the version 2 root. Member repositories keep their own license files. |
| `workplace.json` | Existing version 1 contract, the sole editable membership list. Join by `profileId` and use `origin`. Governance locators declare where an installed owner supplies instructions. |
| `composition.json` | Version 1 locators, exact pins, typed edges and independent package claims. |
| `recipes/solution.json` | Version 1 descriptions of managed projects, native targets, filters and package selectors. |

For a licensed root, include exactly `!/LICENSE` after `!/Bootstrap.ps1`
in the generated ignore list. Commit the file and policy together with a
compatible bootstrap. Use the exact uppercase name and reserve it when
choosing member folders. The reader checks the same size, content and Git
integrity rules as for other portable text. It does not select a license type.

In an installed workspace, compare the reviewed workplace bytes with the
active projection and resolve each member again through the binding, registry
and adapters. An older historical commit never wins over a live registration.
Stop on disagreement. Use the owner's supported installation transition to
change a projection. Preserve the prior history. Fresh preparation never
copies those files or registers a machine.

Keep machine identifiers, access decisions, application settings, local
paths, evidence, personal attachments, credentials, caches, worktrees,
binaries, generated solutions and databases out of every portable file.
Review the **whole repository history** independently before any publication.
The reader checks the selected tree and archive. It cannot approve the
meaning of prose, the trustworthiness of a remote or the contents of older
commits.

## Definition fields

The [definition reader](../../src/VoidAgent.Composition/Definition.ps1)
implements the field checks. Write JSON in UTF-8 without a byte order mark.
Use forward slashes in relative paths. Compute lowercase SHA-256 on the
actual bytes. Review and commit changes to a recipe or projection together
with the corresponding digest.

- `schemaVersion` is the integer 1 or 2. Only version 2 declares the root layout.
  `workplaceSha256` and `recipeSha256`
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

For v2 clone the workspace repository directly into its final directory.
Review the root revision and script first. On a clean machine run
`./Bootstrap.ps1` to inspect the selection without an installed VAW. Supply
the reviewed revision and explicit acquisition budget to fetch missing
members. Use the script's preview, prepare and verify actions as below.
Provision SDKs independently. A bootstrap cannot install the VAW, recover
private state or publish a product. For installed workspaces use the VAW
command with the same path for both roots.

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

## Shared documentation

Choose one owner for the shared records. A workspace with a private
documentation owner can omit the shared set. For portable records, keep
`README.md` at the root and use one workspace-owned `Docs` or `docs`
directory. The only additional paths are `ROADMAP.md`, `TODO.md`,
`FINDINGS.md`, `ISSUES.md`, `VALIDATION_REQUIREMENTS.md`, `VALIDATIONS.md`,
`CHANGELOG.md`, `HISTORY.md` and `tracking.json` in that directory.
Other contents stay ignored. A member, nested repository or redirected
directory cannot supply the shared records.

1. Preview the [documentation pack](../documentation/documentation-foundation.md#adopt-without-rewriting)
   with `-Scope workspace -IncludeHistory` and the selected relative config
   path. Check the exact names before applying. Preserve earlier material.
2. Keep the generated `tracking` section with version 1, foundation enabled
   and the eight distinct kind/path pairs. Add only `scopeId` equal to the
   workplace ID and `requiredDocuments` equal to `["README.md"]`.
   Run the tracking and link checks. Keep private logs and runtime data
   outside the authored files.
3. Upgrade discovery in any installed adapters before changing the root.
   From the reviewed VAW source, generate both files in a staging directory.
   Compare the results before adopting them together with the documents.

   ```powershell
   . ./src/VoidAgent.Composition/Definition.ps1
   . ./scripts/composition/Bootstrap.ps1
   $withLicense = Test-Path -LiteralPath (Join-Path $stage 'LICENSE') -PathType Leaf
   $policy = Get-CompositionIgnoreText $folder -WithLicense:$withLicense
   [IO.File]::WriteAllText((Join-Path $stage '.gitignore'), $policy)
   [IO.File]::WriteAllBytes((Join-Path $stage 'Bootstrap.ps1'), (Get-CompositionBootstrapBytes))
   ```

4. Commit the reviewed set together. Run root audit and qualified inspection,
   preview and verification at that commit. Check history and the archive
   before publication. The original bootstrap remains valid only for the
   seven-file layout. Revert the entire layout change before restoring an
   older reader. Local indexing requires its own explicit review.

## Root migration

Use [workspace-root.ps1](../../scripts/workspace-root.ps1) on a quiescent,
installed Windows workspace with an existing state directory. First qualify a
compatible runtime and update all adapters through the supported transition.
Keep the sibling repository on its reviewed main commit, with a clean index,
full history and no shared object store or other checkout. Protect the
original until recovery and acceptance are complete.

```powershell
$move = './scripts/workspace-root.ps1'
$inspection = & $move -Action inspect -Root $workspace
# Compare the reported commit, refs and file set with the reviewed source.
$draft = & $move -Action stage -Root $workspace -SourceRevision $approvedSource
$draft | Format-List
$request = @{
    Root = $workspace
    OperationId = $draft.OperationId
    PlanId = $draft.PlanId
}
# Only after reviewing this exact migration
& $move -Action apply @request
& $move -Action verify @request
& $move -Action audit -Root $workspace
```

Staging writes private recovery data, a complete local Git bundle and an
independent candidate below `.governance/state/root-migration/`. The new
commit descends directly from the original main. The source repository stays
intact. Apply revalidates the preview and installs the approved entries by
no-overwrite moves, with Git metadata last. Run the ordinary qualified
composition verification, binding and installation checks again afterwards.

If interrupted, stop other writers. Read the pending record and the original
review. Run `& $move -Action recover @request` with the same two IDs.
Recovery withdraws only owned entries into the private candidate. A changed
file, foreign addition to the recipes directory or advanced Git ref requires
review. Do not use this operation to revert product changes. Once the
workspace is accepted and the original sibling is retired, preserve later
history by making forward changes. Source retirement requires its own
decision. No operation here publishes a ref.

Audit is a local structural check of the conversion, including local
branches and tags, current index, reachable trees, approved generator
bytes and selected archive. Review the actual destination, outgoing refs,
authorship, history and data policy separately before any publication.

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
