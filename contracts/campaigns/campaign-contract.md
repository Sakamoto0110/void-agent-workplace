# Campaign contract

Contract ID: `void.campaign/1`

## Operational status: frozen

Campaigns are temporarily frozen by owner decision (2026-09-12). Do not
create, plan, execute, resume, or persist new campaign records. Historical
inspection remains permitted; previous PASS records do not authorize work.
The runtime rejects planning, execution, and record persistence. Native agents
must honor the same stop, including manual workarounds outside the runner.
Reactivation requires a new explicit owner decision and review of the deferred
campaign findings. Premises and generic workflow/continuity remain active.

Existing schemas, catalog/profile references, records, and implementation are
retained for compatibility and inspection, not as evidence of availability.
This freeze overrides the preserved design below. Previously installed copies
are not automatically updated; packages built from this source include it.

## Owner rationale clarified on 2026-11-13

The freeze was preventive. The owner identified a hypothesis that an agent
could create nested campaigns and thereby introduce planning and records
parallel to ROADMAP -> TODO -> TASKLIST. Automatic nesting was not established
as an observed incident or a demonstrated runner behavior. Its perceived risk
was sufficient to stop use, particularly because confused scopes and records
could lead to incorrect finalizer activation.

Campaigns had been useful in only two or three exceptional runs, each taking
roughly eight to twelve hours, such as stress tests, process recovery after
fault injection and memory-leak detection. That limited need did not justify
keeping the risk active. The implementation was retained for a possible future
redesign with explicit safeguards and a concrete long-running use case.

This rationale does not reopen campaigns, establish that hypothetical failures
occurred, or resolve any independently documented implementation findings.
Ordinary hierarchical planning and documentation tracking do not use campaigns.

## Preserved design (inactive)

A campaign is a reusable execution envelope for two or more already-authorized
stages that share a baseline, scope, state, finalizer, or evidence boundary.
Campaign creation and execution consume authority; they never create it.

Void owns manifest shape, state transitions, planning, scope enforcement,
fingerprinting, finalizer deduplication, and execution-record semantics. A
profile supplies project-owned authority references, path scope, validation
inputs, and any stricter execution policy.

Planning is read-only. Execution requires an explicit execution request and
uses direct executables plus argument arrays, never a shell command string.
Prior success satisfies only the same finalizer, phase, and change fingerprint.
Changed content, baseline, scope, or finalizer identity invalidates reuse.

Campaign state separates source, build, test, API, runtime, interactive,
package, publication, and external-consumer evidence. A runner does not mark a
project task, release, or product outcome complete.
