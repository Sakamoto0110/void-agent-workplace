# State-machine contract

Contract ID: `void.workflow-state/1`

Void state machines are versioned definitions interpreted by the shared state
runtime. Agents do not invent transitions from prose.

A definition declares a stable machine ID, version, initial state, terminal
states, and explicit event-driven transitions. A state record contains the
current state, monotonically increasing revision, and append-only transition
history. Each transition records its event, previous state, next state,
producer, timestamp, and reason.

The runtime rejects unknown events, ambiguous transitions, transitions from a
terminal state, stale expected revisions, and unsupported definition versions.
Profiles may select a state machine and supply scope, but may not redefine its
shared states or transition meaning.

Transitions and persistence enforce the exact running platform version and,
for scoped records, explicit current profile ID/revision. Obtain these values
from trusted current context, never by copying the record's historical pins.
The [continuation contract](../continuity/pause-resumption-contract.md#current-continuation-context)
defines this boundary. Historical readers remain available. No pin rewriting,
cross-version override, or automatic record migration is provided.

## Structural and semantic validation

JSON Schema remains the structural layer. Shared record readers and constructors,
workflow readers, transitions, persistence, and checkpoint creation additionally
validate the trajectory against the trusted selected definition. History must
begin with `initialize`, revision zero, null source, and the initial state.
Subsequent revisions are consecutive; every event/from/to must follow the
definition and preceding entry. The outer revision equals the final history
revision and the current state equals the final destination. No trajectory may
continue beyond a terminal state. Unknown machine IDs/versions are rejected,
not inferred from incoming record fields. Custom definitions require an explicit
`DefinitionPath` (or `StateMachineDefinitionPath` on shared record APIs).

This proves internal consistency with that definition, not that the narrated
work occurred, that timestamps are trusted, or that the producer is authenticated.

## Persistence and stale writers

`Save-VoidAgentWorkflowRecord` checks `ExpectedRevision` against a freshly read,
validated persisted record, not just the candidate held in memory. An update
requires the same identity, scope, creation provenance, unchanged history prefix,
and exactly one additional revision. Missing update targets are rejected.
`ExpectedRevision = -1` means expect absence: initial persistence may store a
complete valid trajectory but must not replace an existing file. Updates require
an explicit non-negative expected revision. The transition CLI carries the
revision it read through to persistence, including when the caller omits it.

This is optimistic stale-write rejection followed by an atomic filesystem write,
not an atomic compare-and-swap operation. Another writer can still race between
the persisted check and replacement (including simultaneous initial creation).
There is no locking framework, serialization, merge, retry, or general
simultaneous-writer guarantee. A rejected stale writer must reread and obtain
any necessary authority before deciding what to do next; rejection does not
authorize an automatic retry. A persisted state remains coordination data, not
product truth, task authorization, or executed evidence.
