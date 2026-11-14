# Planning, evidence and closure

Contract ID: `void.planning/1`

An optional TODO `Breakdown` must be one relative Markdown link to a selected
tasklist document containing tasks whose Parent is that TODO. A shared tasklist
may contain several TODOs' tasks. The link is a discovery route; Parent remains
the owner relation. An unrelated or empty tasklist cannot satisfy Breakdown.

Explicit tracking selections always receive link checks. A selected file that
also matches `exclude` is a configuration error, and selected files must use
durable Markdown paths. `checkdocs.ps1 -TrackingOnly` checks a nonempty explicitly
selected scope plus required/additional documents without discovering unrelated
Git documents. It does not replace a consumer's broader legacy checker.
Both readers ignore fenced examples, including longer closing fences and
unclosed fences extending to the end of the document.

## Ownership

ROADMAP owns the overall picture, rationale, outcomes, phases and acceptance
criteria. TODO owns accepted work needed to reach those outcomes. TASKLIST is
optional decomposition of large TODO items. A child references its parent and
adds detail without copying it. Direct owner instructions can authorize work;
record the accepted scope without creating a second competing scheduler.

Workspace governance defines shared rules; project profiles specialize routes,
commands and product contracts. Product repositories remain independently
readable. Machine-local bindings and execution state are not durable authority.

## One hierarchy

ROADMAP may contain nested objectives. Each deliverable roadmap item owns a
group of TODO items. A large TODO item may own a TASKLIST; small items need no
TASKLIST. A group may contain one item. Membership follows explicit parent
references, never a guessed identifier prefix or a folder name.

Work IDs remain stable and are not reused after closure. A child has one parent
in the same planning scope. References across scopes describe dependencies;
they do not create a second owner or another schedule. Work cannot parent
itself or form a cycle. A roadmap item may parent another roadmap item, a TODO
item must parent to a roadmap item, and a task must parent to a TODO item.

| Event | Required propagation |
|---|---|
| One task completes | Update its local status; no individual completion report. |
| All tasks for a TODO complete | Record one child-completion report on that TODO. |
| One TODO completes | Update its local status; no individual upward report. |
| All TODOs in a roadmap item's group complete | Record one child-completion report on that roadmap item. |
| A roadmap item completes | It may produce a CHANGELOG entry and a HISTORY entry. |

A report is metadata on the receiving work item, not another work item,
queue, runtime workflow, or campaign. Its stable report ID identifies that
completion once. Rechecking the same completed group must not create another
report. Reopening work makes its prior report historical; retain that report
in HISTORY before replacing its active reference. A later completion uses a
new report ID. Never silently reuse an old completion as evidence for changed
membership or acceptance criteria.

For a roadmap item with only nested roadmap children, those outcomes support
its acceptance criteria; nesting does not introduce a new reporting stream.
A parent with unfinished children cannot be marked completed. Completed
children make a parent eligible for acceptance; they do not prove its own
integration or acceptance criteria. A blocked or cancelled child does not
count as completed. Disposition or scope changes require an explicit decision.

A configured tracking document set is one planning scope. Work IDs, record IDs
and active report IDs are unique throughout that set. A roadmap item decomposes
into either roadmap children or TODO children, not a mixture. A completed
roadmap item must have at least one declared child. A TODO may complete without
tasks. A report requires a nonempty, fully completed group of the appropriate
child kind; no tasklist or report is fabricated for a small TODO.

Findings and confirmed issues can be recorded at any point during work.
Recording either does not promote it into TODO. New work can also originate
directly from an accepted roadmap objective or owner instruction.

## Closure

HISTORY is the default owner of a new roadmap closure. Its entry preserves the
original objective, rationale, acceptance criteria and their dispositions,
planning baseline, related work IDs, evidence and limitations. It may link an
existing or extensive evidence document. Do not require a third full narrative
beside HISTORY and CHANGELOG. See the [record contract](tracking-records.md).

Keep completed child status available until its group has been consolidated.
After closure, active lists may be reduced only when all incoming references
still resolve to the same work identity and the preserved planning baseline is
available. Retaining a small completed entry is valid. Never remove a link
target merely because Git retains its old bytes. An active roadmap parent
retains its progress and evidence. Never invent an original roadmap block for
legacy work that had none: state the limitation and reference its actual scope.
Keep permanent rules and freezes in their governing document.

Existing historical records retain their original evidence and identifiers.
Existing standalone closure documents remain valid historical owners. Keep
their paths and identifiers and link them from HISTORY when needed. Adoption
does not rewrite them into the new format or change their claims. Retain
roadmap rationale and acceptance text separately from the recorded outcome.

## Opt-in Markdown representation

The [tracking example](../../examples/documentation/tracking/README.md) defines
a small inspectable representation, selected with `tracking.version: 1` and
`tracking.documents` in a checkdocs configuration. Each selection names `path`
and `kind` (`roadmap`, `todo`, or `tasklist`). New entries follow the single
literal marker `<!-- vaw-tracking:1 -->`. Content before it is legacy content
and is not reclassified by the tracking checks.

Each level-two heading starts one entry. Work entries have `Work ID`, `Parent`,
`Status`, and `Acceptance` fields. Parent is `none` for a root roadmap item or
one Markdown link to the actual parent entry. Status is `planned`, `active`,
`blocked`, `completed`, or `cancelled`. A completed entry also has `Evidence`.
TODO and roadmap entries have `Child report: none` or a unique report ID. Tasks
have no child report. TODO entries may use the existing `Breakdown` link to
make their tasklist discoverable. The explicit task parents own membership.

The configured document set must contain every parent and child needed for a
selected planning scope. An omitted document is not proof that a group is
complete. The checker verifies declared structure, not that every real-world
requirement has been declared. Generic workflow records remain independent.
Current-structure checking does not detect that an author reused an ID after
changing historical group membership. Before retiring a report, preserve its
ID, receiving item, member IDs and applicable planning baseline in a HISTORY
correction. Historical reuse and evidence sufficiency require that comparison;
the structural checker must not claim to have performed it.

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
