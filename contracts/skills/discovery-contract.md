# Skill discovery and composition contract

Contract ID: `void.skill-discovery/1`

Global capabilities are identified by stable IDs and exact versions. A project
profile selects available capabilities; an agent manifest maps those capabilities
to native skills. Availability does not require loading every skill into context.

Discovery never infers support from filenames. A selected capability must exist
at the requested version, and every capability that requires an agent skill
must be covered by exactly one installed native skill. One native skill may
cover several related capabilities.

Profiles may add project-specific native skills. Those skills can specialize a
workflow, but cannot redefine platform contracts, state semantics, or output
record fields.

Binding establishes project identity, explicitly scoped compatibility, and
authority routes. Catalog commands check Common requirements and return that
scope as `bindingCompatibility`; task-route readiness is checked separately.
Discovery then exposes a compact catalog of available names and descriptions.
Load a skill when its description matches the task or the user explicitly requests
it. Read its instructions before performing its operations, and read declared
contracts and supporting resources when the requested operation needs them.
An unrelated capability, including a frozen one, is not a bootstrap reading
prerequisite. Restrictions still apply whenever that capability is used.

`skills list` returns metadata only. `skills show <name>` returns that exact
skill's instructions and declared contract/schema paths, without executing an
operation or loading other skill bodies. A name absent from the active agent's
catalog is an error, not permission to substitute another skill or profile.

Reuse content already available in the current session when it still corresponds
to the active package or source. Catalog discovery is not a full package audit
or proof of instruction compliance; installation validation remains separate.

Composition must select each capability ID once, even when repeated selections
use the same version. Identity mismatches, ambiguous resource mappings, and
unsafe paths remain errors in both listing and inspection.

Listing retains usable entries when another skill's file or frontmatter is
unavailable. The result retains `status: catalog`, sets `complete: false`, and
includes `skill_unavailable` diagnostics with the affected name and path. An
explicit request for that unavailable skill still fails. An empty partial
catalog is not a declaration that no skills are configured.

Inspection returns the selected instructions even when declared dependency
files are missing. It retains `status: skill`, sets `complete: false`, and
includes `dependency_missing` diagnostics; contract entries expose `available`
and `missingPaths`. These fields describe file presence, not schema validity,
permission, or operation readiness. Healthy responses have `complete: true` and
an empty diagnostics array. Partial responses exit successfully so callers can
inspect usable content; JSON and text output both disclose the limitation.

Before an action, read its required contracts and use the operation's validating
API. For documentation persistence, `Save-VoidAgentRecord` validates the record
with the trusted profile's `DocumentationSchemaPath` before creating or replacing
the destination; a missing or invalid schema must reject the write. This does
not mechanically prove a prose contract was read or constrain arbitrary writes
outside that API. Catalog inspection never supplies that guarantee.
