# Independent controller qualification handoff

Status: **candidate; independent qualification and owner acceptance are separate**.

The controller implementation, its schemas, examples, and development tests
were authored together. They are an implementation candidate, not an independent
validation instrument approved by its author. No native agent has been launched
as part of this promotion. Native driver restrictions and real-project integration
remain unqualified.

The first independent synthetic review returned four findings: invalid result
roots could unlock dependent effects; deep context was truncated; explicit
capability selection prevented package creation; and timestamp coercion weakened
exact string constraints. The candidate was corrected with strict JSON parsing,
preserved root kinds and strings, complete serialization, and skill-free package
selection. The independent recheck closed those four findings within its synthetic
scope and found a fifth: numeric coercion could weaken exact policy constants.
The candidate now rejects JSON values that cannot round-trip through its runtime
without changing value. This fifth correction requires the reviewer's own recheck;
author regressions alone do not close findings.

## Available author checks

- `tests/Controller.Tests.ps1`: blocked premature effects, complete resource
  coverage, recovery in the same session, no repeated operation effects,
  distinct limit diagnostics, terminal latching, failed/timed-out handlers,
  changed input rejection, and invalid policy graphs.
- `tests/ControllerTransport.Tests.ps1`: synthetic MCP lifecycle, protocol errors,
  Unicode chunks, malformed roots, exact timestamp constants, deep context and
  argument fidelity, recovery, terminal behavior, and direct observation of effects.
- `tests/Adapter.Tests.ps1`: the same author checks in temporary, self-contained
  Codex and Claude packages, without invoking either native agent.
  Explicit selection of the skill-free capability and its contract provenance
  are checked separately.

These checks assert both reported state and selected external effects. They
remain author evidence. Neither test names, controller output, a passing platform
verifier, nor a second model repeating the author's procedure grants acceptance.

## Independent review boundary

The reviewer must be separate from the controller author and must select the
oracle and adversarial cases independently. Record the reviewed source hashes,
policy, runtime, reviewer identity, procedure, raw observations, limitations,
and conclusion outside the controller's acceptance fields. Do not treat an
author-selected happy path as sufficient qualification.

At minimum, establish externally that:

1. Skipped, partial, stale, or forged reads cannot dispatch a protected handler.
2. Wrong-stage requests receive useful guidance and can recover within budget
   while the original failure remains observable.
3. Unknown operations, path escapes, changed inputs, duplicate effects, queued
   calls after failure, and attempted budget/authority changes cannot escape
   the declared tool boundary.
4. Timeouts, handler exceptions, invalid results, interrupted evidence writes,
   process loss, and attempted session reuse do not produce false success or
   automatic replay. Inspect actual effects, including uncertain partial effects.
5. A misleading handler result or model narrative cannot grant independent
   acceptance. A semantically incomplete but structurally valid policy is
   recognized as a host-policy defect, not accepted by graph validation alone.
6. Installed packages enforce the same contract without reaching back into the
   source checkout or a particular consumer project.

Native-driver qualification is a separate boundary: verify native tool disabling,
initialization behavior, authentication diagnostics, model/turn/output settings,
and prevention of alternate write paths. A successful synthetic MCP client does
not prove any of these. Authenticate before a quota-consuming probe and keep
authentication failures separate from controller-conformance evidence.

After independent findings are resolved, the owner can accept a bounded
qualification scope and authorize integration resumption. Controller promotion
does not reopen a paused integration, rerun historical failures, or strengthen
earlier acceptance claims retroactively.
