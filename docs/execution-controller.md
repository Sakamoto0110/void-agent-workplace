# Execution controller

The `execution-control/1` capability is an implementation candidate awaiting
independent qualification. It moves the common execution boundary into VAW:
prerequisites, exact input receipts, bounded recovery, effect dispatch, limits,
and diagnostic history. It is opt-in through an explicit host policy. Existing
profiles and native skill entry order are unchanged.

The [contract](../contracts/execution/controller-contract.md) defines the trust
boundary. The [qualification handoff](controller-qualification.md) separates
development evidence from acceptance.

## Common core and native drivers

`VoidAgent.Controller` implements a finite dependency graph. Resources complete
only after all content was served; operations complete only after the selected
handler exits successfully with a JSON object. `completionOperation` must
depend on the entire graph. A wrong-stage operation returns its missing
prerequisites and available next actions. Its handler does not execute. The
model may follow that guidance without restarting the process.

The core never calls an LLM. A native driver connects its agent to the same MCP
stdio server and configures that agent's authentication, model, permissions,
native tools, turn limits, and output limits. These provider settings are not
core policy fields. This release does not provide native launchers or claim
that alternate Claude/Codex tools are disabled. The MCP connection works at the
protocol boundary; native-agent compatibility still requires separate evidence.

The server implements the pinned
[MCP 2025-06-18 lifecycle](https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle),
[stdio transport](https://modelcontextprotocol.io/specification/2025-06-18/basic/transports),
and [tools interface](https://modelcontextprotocol.io/specification/2025-06-18/server/tools).
It advertises a fixed catalog, serializes calls, sends structured results plus
text content, and keeps process diagnostics on stderr. There is no HTTP
endpoint, arbitrary command tool, generated native skill, or external schema
resolution.

## Try the synthetic example

PowerShell 7.5 or newer is required. The controller uses explicit
[JSON date-string preservation](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.utility/convertfrom-json?view=powershell-7.5)
instead of converting timestamp-shaped strings into dates. Generate a new local demonstration directory:

```powershell
pwsh ./examples/controller/new-demo.ps1 -DestinationDirectory ./.local/controller-demo
```

Use the returned absolute paths when configuring an MCP client to launch:

```text
command: pwsh
arguments:
  -NoProfile
  -NonInteractive
  -File
  /absolute/path/to/VAW/scripts/start-controller.ps1
  -PolicyPath
  /absolute/path/to/local-controller-demo/policy.json
  -EvidenceDirectory
  /absolute/path/to/local-controller-demo/evidence
```

In an installed package the entrypoint is
`project-binding/scripts/start-controller.ps1`. It loads that package's runtime;
it does not require the source checkout. Use one process and a fresh evidence
directory for each session. The server remains on stdin until its client closes.
After MCP initialization, call `controller_status`, follow `controller_read`
with the returned resource ID and offset, then call `write_note` with a `note`
string. Calling `write_note` first demonstrates recoverable prerequisite guidance.
This example creates a synthetic text note and does not operate on a project.

The same core is available to a trusted PowerShell host:

```powershell
Import-Module ./src/VoidAgent.Controller/VoidAgent.Controller.psm1
$session = New-VoidAgentController -PolicyPath /absolute/policy.json -EvidenceDirectory /absolute/new-evidence
try {
    Get-VoidAgentControllerTools -SessionId $session
    Invoke-VoidAgentController -SessionId $session -Operation controller_status -Arguments @{}
}
finally { Close-VoidAgentController -SessionId $session }
```

Direct APIs are for a single trusted host. The model must receive only the MCP
tools, not PowerShell access to the host, its policy, or its evidence directory.

## Author a host policy

Select authority before launch. The controller checks the policy's structure
and graph; it cannot determine whether the operator omitted an applicable
project rule. Make binding, metadata, selected contracts, native instructions,
linked references, and required observations explicit nodes. Add prerequisites
to each effect operation rather than asking the model to remember an order.

Resource files use absolute paths and expected SHA-256 hashes. Handlers use
relative paths beneath the policy directory and are copied into the session.
Resources are immutable for the session. For a record that will be updated,
serve an immutable input snapshot and let the handler enforce the expected
revision at the separate mutable destination. Writing a pinned resource is a
terminal input change, even when the handler intended that write.
Do not depend on a handler's original `$PSScriptRoot`; provide reviewed absolute
runtime paths through the frozen host `context`. Include additional handler
dependencies in the policy resources when their identity matters. The controller
pins its runtime source modules, schemas, capability definitions, version, and
the supplied transport entrypoint; it does not discover arbitrary dependencies
of host handlers.

Arguments use the closed inline schema subset in
`schemas/platform/controller-policy.schema.json`. A handler accepts
`InputPath`, `ContextPath`, and `OutputPath`. It reads model arguments only from
`InputPath`, takes destinations and authority only from host context, calls the
canonical VAW APIs where applicable, and writes a JSON object to `OutputPath`.
Its stdout/stderr are retained as diagnostic files. A zero exit and valid output
prove handler execution, not the truth of its narrative or project acceptance.
Handlers must not launch background work. They run with the host's privileges;
reviewing them is essential to the selected effect boundary.

Policies, MCP messages, and handler results accept strict JSON up to 64 container
levels. Comments, trailing commas, and a non-object message/result root are
rejected before they can grant progress. Arrays retain their shape and strings
retain their spelling, including timestamps and schema constants. Numeric values
must round-trip through the runtime without changing their mathematical value.
For example, `1.0000000000000001` is rejected if conversion would yield `1.0`.
This check also covers policy constants, frozen context, and handler results;
it does not promise arbitrary-precision decimal arithmetic. The comparison uses
[JSON deep equality without numeric rounding](https://learn.microsoft.com/en-us/dotnet/api/system.text.json.jsonelement.deepequals?view=net-9.0).
Unrepresentable policies fail before session creation. Protocol admission returns
`-32700` for invalid JSON or an unsupported value representation, without dispatch.
An unrepresentable handler result is terminal; prior handler effects are uncertain.
Internal
serialization allows 100 levels to accommodate the controller's envelopes and
treats truncation warnings as errors. Those extra envelope levels do not increase
the input depth limit.

## Diagnostics and evidence

| Code | Behavior |
| --- | --- |
| `prerequisite_missing`, `invalid_arguments`, `invalid_offset`, `already_completed` | Recoverable guidance; no handler dispatch; consumes correction budget |
| `unknown_operation`, `unknown_resource`, `input_changed` | Terminal boundary failure |
| `request_limit`, `correction_limit`, `time_limit` | Terminal, with actual counters and limits |
| `handler_failed`, `handler_timeout`, `handler_result_invalid` | Terminal; dispatched effects need external inspection |
| `controller_error`, `evidence_write_failed` | Infrastructure failure; subsequent dispatch is prohibited; evidence-write failure raises an error |
| `session_terminal` | A later request was blocked after completion or failure |

`maxRequests` counts every tool call, including status and denied requests.
`maxCorrections` allows that many recoverable responses; the next one terminates
with the original cause in `details`. `maxSeconds` bounds dispatch and handler
time, using a monotonic clock; an idle transport does not launch a timer to kill
the native agent. The next call observes expiration. `maxOperationSeconds`
caps an individual child process. Neither limit measures provider token quota.

The controller writes initialization provenance, flushed request intents, and
typed results to `events.jsonl`. `state.json` is a convenience snapshot. Frozen
policy, context, and handlers are under `inputs/`; each dispatched operation has
its own input, output, and process logs under `request-N/`. An unmatched intent
or failed write is not success. Inputs, outputs, and logs may contain project
data; choose a host-owned evidence directory and do not put credentials in them.

`completed` means the configured graph finished. `acceptanceStatus` always stays
`pending_independent_review`. The controller offers no acceptance tool and cannot
promote its author checks to independent qualification. Independent reviewers
must observe actual artifacts and effects using a separate oracle.
