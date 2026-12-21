# One decision for two audiences

**Document ID:** shared-documentation
**Revision:** 1

## Decision

When a guide and an agent handoff need the same facts, the author updates
one authoritative record. A schema validates the record. Each audience gets
its own template. Both outputs must identify the same decision and revision.
The owner accepted this design in [R05](../ROADMAP.md#documentation-policy).

## Why the update is shared

Editing two copies lets a change reach the guide while an agent still acts
on the previous rule. In the [pilot](../research-pilot.md#shared-decision-rehearsal),
the reader withheld the earlier handoff during that interval. It accepted
the replacement only after the source and revision matched.

## Consequences

The guide may explain a term with examples. A handoff may retain just the
next check and a reference. A handoff cannot establish current runtime
state or grant access. A matching digest alone cannot approve new instructions.
