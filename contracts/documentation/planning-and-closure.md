# Planning, evidence and closure

## Ownership

ROADMAP owns the overall picture, rationale, outcomes, phases and acceptance
criteria. TODO owns accepted work needed to reach those outcomes. TASKLIST is
optional decomposition of large TODO items. A child references its parent and
adds detail without copying it. Direct owner instructions can authorize work;
record the accepted scope without creating a second competing scheduler.

Workspace governance defines shared rules; project profiles specialize routes,
commands and product contracts. Product repositories remain independently
readable. Machine-local bindings and execution state are not durable authority.

## Closure

Preserve the completed roadmap block, its outcome and acceptance disposition
in one closure Markdown document. Include important nested decisions only when
they would otherwise be lost; prefer links to existing evidence owners. Record
the planning baseline commit and related work IDs so Git retains the detailed
TODO and task state. Do not copy all three planning documents into an archive.

Remove completed TODO/tasks from active lists and update affected references.
If the roadmap parent is still active, keep its progress and evidence references;
close only the completed child scope. Never invent an original roadmap block
for legacy work that had none: state that limitation and reference its original
scope. Keep permanent rules and freezes in their governing document.

Existing historical records retain their original evidence and identifiers.
Use an index to discover closure records rather than growing completed-work
lists in every active planner. Retain roadmap rationale and acceptance text;
record outcome separately instead of rewriting the original intention.

## Evidence

Requirements state what must be demonstrated. Evidence states source/version,
environment, command or scenario, result, artifacts and limitations. Closure
links each acceptance criterion to evidence or an explicit disposition. Build,
runtime, manual UI, package and publication results are distinct claims.

Evidence details have one canonical owner. A history summary or validation
index may route to that owner. Git retains operational detail; a closure record
must remain understandable without reconstructing a chat or browsing Git logs.

## Structural verification

Check declared document scope, links/anchors, identifiers, metadata and work
relationships. Do not encode particular product names, agent identities, task
prose, archive ordering or a mandatory TASKLIST into the generic mechanism.
Respect Git repository boundaries, ignored state and generated/vendor trees.
Structural validity does not establish semantic consistency or acceptance.

Explicit [scoped documentation checks](scoped-documentation.md) may validate
cross-repository navigation and qualified identities. This opt-in configuration
does not change product ownership or runtime workplace membership.
