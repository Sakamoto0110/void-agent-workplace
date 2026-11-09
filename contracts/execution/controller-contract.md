# Execution controller contract

Contract ID: `void.execution-control/1`

## Ownership and authority

The controller is a generic, optional VAW runtime capability. A trusted host
selects a policy before starting a session. The model receives a finite tool
catalog; it cannot replace the policy, select handler paths, grant prerequisites,
raise limits, or approve the run. Project authority and allowed effects belong
to the host policy and its reviewed handlers, not to the model's narrative.

The common core enforces the same semantics for every agent. An agent driver
owns native initialization, model selection, authentication, tool restrictions,
and transport connection. This version provides an MCP stdio connection, not
a native Claude or Codex launcher. `agentId` is provenance, not authentication.
Connecting a client does not disable its other tools. A driver must restrict
all alternate effect paths before claiming containment of the entire session.

## Policy and initialization

Policies satisfy `schemas/platform/controller-policy.schema.json`. Resource
and operation IDs share a case-sensitive namespace. References must exist,
the prerequisite graph must be acyclic, and the completion operation must
transitively require every other node. Operations execute once per session.
All argument objects are closed. The inline schema subset deliberately
excludes external references, schema downloads, and arbitrary expressions.

Controller execution requires PowerShell 7.5 or newer. Policy, protocol, and
handler-result JSON is parsed strictly with a maximum of 64 container levels;
comments and trailing commas are invalid. Original root kinds and string values
are preserved, including strings resembling timestamps. JSON numbers must survive
conversion to the runtime representation and back with the same mathematical
value. Lossy conversions are rejected, including in constraints and host context;
arbitrary-precision decimal support is not promised. Invalid or unrepresentable
policies fail before session creation; protocol values fail before dispatch;
handler results fail terminally after potentially uncertain effects. Internal serialization
must preserve every admitted value without truncation; envelope headroom does
not grant a larger input depth limit. Invalid handler JSON is terminal and cannot
complete a prerequisite.

Resource paths are explicit absolute files with expected SHA-256 hashes.
Handlers are explicit PowerShell files contained beneath the policy directory;
reparse points on input paths are rejected. Host context is frozen separately
from model arguments. The controller records the policy, runtime, resource,
and handler hashes at initialization, then checks inputs at request boundaries.
Handlers and context are copied into the new evidence directory for execution.

Binding, native instructions, project authority, and observation prerequisites
are policy nodes. VAW does not hardcode a first native `Skill` invocation.
A host must actually include its required authority route; graph consistency
alone cannot establish that the host chose the right route.

## Workplace governance

To start a governed session, the trusted host supplies the optional `workplace`
object in its controller policy. It names the absolute workplace and project
bindings paths and lists the member profiles and routes affected by the session.

```json
"workplace": {
  "path": "C:/work/example",
  "bindingsPath": "C:/state/bindings.json",
  "projects": [
    { "profileId": "engine", "routeIds": ["build"] },
    { "profileId": "editor", "routeIds": [] }
  ]
}
```

An empty `routeIds` array checks every route of that project. An empty
`projects` array is for a workplace-only session. The host selects all affected
members. The controller verifies workplace alignment and requires the selected
project checks, refusing unknown or repeated members and missing authority.
Source and installed controllers use their own definitions and profiles.

Every operation in the session requires complete delivery of the workspace
authority and the selected projects' common and route authority. Project reads
depend on workspace reads. The controller injects these prerequisites even
when an operation has an empty `requires` array. If the workspace blocks an
operation ID present in the policy, initialization fails before creating
evidence or running handlers. An operation's project authority cannot remove
these constraints. Other declared prerequisites still apply.

Generated resource IDs begin with `vaw_governance_`. Available reads report
the level, owner and role or route. Session evidence records that origin along
with pinned hashes. The controller pins the definition, registries, selected
profiles and authority inputs. A change to a pinned input stops the session.
The controller checks delivery and configured operation IDs. The host remains
responsible for the operation catalog, the semantics of prose rules, and
effect paths outside the controller.

## Requests, recovery, and effects

`controller_status` reports progress and concrete available next actions.
`controller_read` serves one pinned resource in contiguous chunks, using
zero-based UTF-16 character offsets. Only a served prefix advances coverage;
an offset cannot skip content. Empty files complete on an explicit read.
Receipts establish content delivery, not comprehension or independent reading
of linked files. Each required linked file must be its own policy resource.

Missing prerequisites, malformed arguments, and already completed operations
are recoverable within a configured correction budget. The rejected operation
has no dispatched handler. The response retains the cause and identifies
available actions. Recovery stays in the same session and preserves the first
error in the ledger; it does not erase a discovery failure or certify discovery.

Unknown operations/resources, changed inputs, exhausted request/time/correction
limits, failed handlers, and handler timeouts are terminal. Diagnostics distinguish
these conditions. The controller never infers provider quota or token exhaustion
from a generic failure. Output-token and native-turn limits belong to drivers.

The stdio host dispatches requests serially. No handler runs after a terminal
result. The intent is flushed before invocation; the result and state follow.
Every tool call, including status and rejected calls, consumes request budget.
The first request above `maxRequests`, or correction above `maxCorrections`,
terminates the session. Elapsed time uses a monotonic clock. Handler execution
is bounded by the smaller of remaining session time and `maxOperationSeconds`.

Handlers receive only `InputPath`, `ContextPath`, and `OutputPath`. They must
write one JSON object to `OutputPath`, exit zero on success, and throw or exit
nonzero on failure. Process output is diagnostic data, never protocol output.
The model does not select a shell command. Trusted handlers remain executable
code with the host's privileges and must enforce their own path, payload,
record, and side-effect boundaries through canonical APIs.

Failure after dispatch can leave effects behind. Timeout kills the handler
process tree on a best-effort basis and marks effects uncertain. There is no
rollback, resume, retry, forced-interruption recovery, OS sandbox, or transaction
across processes. A new session requires a new evidence directory and separate
host authorization. Hash checks detect observed changes, not reverted changes
or all filesystem races. Core APIs assume a trusted single host; direct access
to its process or filesystem is outside the model-tool boundary.

## Evidence and independent acceptance

The evidence directory is exclusively owned for the process lifetime and cannot
be reused. `events.jsonl` contains initialization hashes, request intents,
typed results, and close state. `state.json` is a convenience snapshot; the
ledger may have an unmatched intent after a crash. Missing results mean unknown
effects, never success. Evidence is local and is not cryptographically signed.

Execution status is `active`, `completed`, or `failed`. `completed` means only
that the configured dependency graph completed. Every response and state keeps
`acceptanceStatus: pending_independent_review`. There is no tool to approve,
promote, or independently qualify the controller or its own results.

The author may run development tests and report their results. The author must
not use the instrument they built to grant its own acceptance. An independent
reviewer must choose an external oracle, inspect the implementation and policy,
exercise prohibited effects and recovery, and verify observed artifacts without
trusting controller verdicts. Changing agent/model alone does not establish
independence. Qualification and any later integration resumption are separate
decisions; historical integration acceptance is not upgraded by this feature.
