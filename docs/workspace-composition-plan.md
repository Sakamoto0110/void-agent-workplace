# Block 11 · Reconstructing a workspace

**Status:** Direct preparation and recovery completed. Read the
[outcome](HISTORY.md#workspace-composition-outcome) and
[operator contract](../contracts/binding/workspace-composition.md).
The plan itself grants no access, publication or migration rights.

[Roadmap](ROADMAP.md#workspace-composition) · [Tasks](TODO.md#separate-authority-from-consumption) · [Documentation prerequisite](documentation-foundation-plan.md)

## Recovery target

Given a reviewed composition revision and authorized access to its sources,
a new machine should be able to reconstruct the integration, open the
solution and test it without copying an existing installation. Every product
retains its own Git history, releases and governance. No product needs a
submodule to participate. An ordinary consumer can still take one package.

## Decisions to carry across sessions

| Question | Owner | What to reject |
| --- | --- | --- |
| Who governs a record or member? | One declared authority at module, project or workspace scope | A dependency creating a second owner or a second editable issue |
| Which repositories belong together? | The existing [workplace definition](../contracts/binding/workplace-binding-contract.md) and member profiles | A second editable membership list or discovery by folder label |
| What does a consumer need? | A typed dependency with its source or package requirement, resolved locally when required | Implicit ownership, permissions, publication or enrollment of a dependency |
| Which builds work together? | The approved [baseline](baseline.md) and product compatibility checks | Treating an aligned profile revision as a product version or compatible Git set |
| Which changes may ship? | The deployment plan for the selected targets and its approval | Publishing every validated dependency |
| Where does it run? | The local registry, binding, grants and instance state | Exporting a path, installation or access decision as a portable definition |

Use the existing workplace member keys for joins. One dependency can have many
consumers on different revisions. Source, package and local resolution are
distinct. A shared checkout with incompatible requirements must yield an
explicit conflict. Do not invent a priority between competing authorities.
Decide explicitly how a dependency cycle affects build stages. A cycle of
documentation links is normal and must not block the build.

## Repository boundary

Prefer an independent integration repository beside the materialized workspace.
The current [discovery implementation](../src/VoidAgent.Workplace/VoidAgent.Workplace.psm1)
rejects Git at the workspace root. A fifth immediate child with Git is an
unexpected member. The reserved governance directory is excluded from discovery
but contains private state and is subject to permanent uninstall. Neither an
ignore file nor a private remote makes that directory portable.

Distribute only generic contracts, templates, validators and preparation
scripts from VAW. The product owner decides which authored integration files
may enter their own repository. Start an export from an empty staging list.
Review each relative input, its provenance, its content and the final Git
tree and archive. Exclude machine identifiers, bindings, authorizations,
user data, credentials, local history, evidence stores, toolchains, caches,
databases, worktrees and generated files. Include reviewed build recipes.
An existing private Git history stays private. Never infer export eligibility
from local Git exclusions.

## Sequence and stop conditions

1. **T29 · Authority.** Inventory definitions, dependencies and entry points
   read-only. Classify each input as authored, generated, product-specific
   or private. Review discrepancies between Git, working tree, registry and
   activation. Preserve unknowns and dirty files. Approve the relationship
   rules and a transition strategy for older definitions before writing code.
2. **T30 · Composition.** Design the portable input schema and an offline
   preview. Verify existing product remotes and identities before reuse.
   Specify where the versioned workplace definition lives and how a local
   projection is verified against it. Block ambiguous ownership and drift.
   Leave existing checkouts, branches, untracked files and registrations intact.
3. **T31 · Reconstruction.** Use an independent integration repository and
   existing members. Include a shared library consumed at two
   revisions, an external package, a generated solution and a standalone
   project whose name collides with one member. Exercise development and
   qualified reconstruction separately. The latter requires exact approved
   inputs. Discover build tools, limit disk use before writing and capture
   the [recipe](../contracts/cleanup/build-artifacts.md) before a build.
   Check every filter and project reference after generation. Run twice.
4. **T32 · Recovery.** Interrupt preparation at each write boundary. Test
   missing sources, a changed remote, dirty checkout, stale definition,
   incompatible dependency, missing generator, duplicate owner, link escape,
   disk exhaustion and concurrent change. Restore only owned changes and
   verify prior identities, files and active readers. Preserve unresolved work.
   Prove that uninstall of one consumer keeps shared assets and other consumers
   available. Verify document routing, Bridge scope, baseline, package selection
   and deployment preview without issuing any live operation.

Exercise recovery only on owned integration outputs. A clean-room trial on
a copy, new remotes and publication each require their own decisions.
Preserve existing policy holds. No general sweep, worktree retirement or
installation transition belongs to this campaign.

## Handoff from Block 10

Use the stable scope, document and record identities, local authority and
read-only aggregation rules from Block 10. Recheck their actual status before
starting. Rebuild projections when a member moves. Verify owner, reference and
content identity instead of treating an old path, index offset or folder name
as authority. A cloned definition must work without yesterday's index.

After compaction read the roadmap, first unfinished task and last owner
decision. Private installation inventories and rehearsal records stay with
their owners under the [local instance rule](architecture.md#user-owned-instances).
