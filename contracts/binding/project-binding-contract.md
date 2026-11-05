# Project binding contract

Contract ID: `void.project-binding/1`

A project binding maps one explicitly selected configured Git remote identity
and remote name to one project profile ID and exact revision. Resolution is
local, does not contact the remote host, and never creates or changes a remote.

The target profile must accept the normalized remote identity. A revision
mismatch fails closed until the binding is explicitly updated. Every declared
project path must be relative and contained within the repository root.

## Compatibility scopes

Default resolution uses `CompatibilityScope All`: all required paths, common
authority, and every route authority path must exist. Its successful status
remains `bound`. Existing callers and default registration/installation retain
this full check.

Explicit `CompatibilityScope Common` checks existence of all
`compatibility.requiredPaths` and every entry in `authority`. Route-specific
existence is deferred. Explicit `CompatibilityScope Routes` adds every authority
path for the nonempty, exact `RouteId` selection. All selected routes must pass.
Unknown, duplicate selected, or ambiguous declared IDs reject; IDs are case
sensitive. `RouteId` is invalid outside Routes scope. Unsafe declared paths are
rejected even when their route is not selected; only existence is deferred.

Successful Common/Routes resolution uses `bound_scoped`, never `bound`. Its
`compatibility` object includes `scope` (`all`, `common`, or `routes`),
`checkedRouteIds`, and `uncheckedRouteIds`. Incompatible results also report
the requested scope and attempted route checks with missing/invalid paths.
The `routes` collection remains routing metadata, not proof that every route
was checked. Even selecting every route explicitly remains a scoped result.

CLI resolution exits 0 for either successful status; callers must inspect the
status and scope appropriate to their operation. The catalog explicitly requests
Common and exposes `bindingCompatibility` in JSON and the limited scope in text.
Its successful listing or inspection does not establish task-route readiness.

Registration accepts explicit Common for guided bootstrap before optional routes
are ready. Its response discloses `compatibilityScope`; the registry still pins
only remote identity/name and profile ID/revision. It does not store or reuse a
successful compatibility check. Full resolution and the installation CLI still
reject a missing route after Common registration. Registration defaults to All.

Before task operations, select every applicable route from the profile's routing
metadata and resolve Routes with those IDs, or use All. There is no automatic
route classifier or generic operation write barrier in this API. Recheck when
the task scope or relevant project files change. No installed historical package
is migrated by a source edit.

A successful resolution also reports `workplaces`, the registered workplaces whose
members include the bound remote. See `void.workplace-binding/1`.

Binding establishes identity, compatibility, and routing only. It grants no
authority to edit source, commit, push, publish, deploy, change visibility, or
contact an external service.
