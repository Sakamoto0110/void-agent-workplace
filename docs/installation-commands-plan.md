# Plan: installation commands for agents (pause, check, update, uninstall)

Status: accepted by the owner on 2026-12-10 and authorized for implementation in the same
instruction. Roadmap item: [VAW-OPS-R008](../operations/tracking/installation-maintenance/ROADMAP.md#vaw-ops-r008).

## Why

VAW is called by agents. The lifecycle work prepared for 0.15 (activation pause/resume,
skill disable/enable, delete/purge, integration inspection, prepare-update) was correct in
substance but named ambiguously: "activation" names both the act and the registered thing,
and `pause`, `disable`, `delete` and `purge` do not say what they affect. A command an agent
can misread is a command an agent can misuse. The owner reviewed the names and decided the
surface below.

## Decisions (owner, 2026-12-10)

1. Top-level verbs on the script itself: the script is VAW, so `vaw.ps1 pause` reads as
   "pause VAW". No `installation`/`activation` noun in front of lifecycle verbs.
2. Two pause levels and one way back:
   - `vaw.ps1 pause`: VAW operations that change anything are refused; skills stay visible.
   - `vaw.ps1 pause -All`: operations refused and skills hidden, including the native skill
     files agents load from disk; the only visible skill explains how to resume.
   - `vaw.ps1 resume`: undoes either level. It is always available.
   Read-only operations (status, check, binding resolution, skill listing while not fully
   paused) always work, because they verify and do not intervene.
3. `vaw.ps1 check`: the full read-only verification of an installation (formerly `inspect status`).
4. Update is split so that preparing never changes what agents run:
   - `vaw.ps1 update -Check`: read-only; reports what would change and returns a check code.
   - `vaw.ps1 update`: builds and qualifies the new generation beside the active one. Without a
     current check code it warns: interactively it asks for confirmation; non-interactively it
     refuses unless `-Unchecked` is given, which is recorded.
   - `vaw.ps1 update -Apply`: switches to the prepared generation atomically and restores the
     previous selection automatically if verification fails.
   - `vaw.ps1 rollback`: returns to the generation that the last apply replaced.
   "Check" therefore always means read-only in VAW.
5. `vaw.ps1 uninstall`: previews by default; `-Apply` performs it; `-IncludeGovernance` also
   removes `.governance` and keeps the two typed confirmations of the former purge.
6. Target: inside a registered project or workspace the command acts on that installation;
   elsewhere it requires `-Id` and never guesses. Every response names the installation.

## Mapping from the prepared work

| Prepared (uncommitted) | Command |
|---|---|
| `activation pause` / `resume` | `pause` / `resume` |
| `activation disable` / `enable` | part of `pause -All` / `resume` |
| `activation delete` / `purge` | `uninstall -Apply` / `uninstall -Apply -IncludeGovernance` |
| `inspect status` | `check` |
| `installation prepare-update` | `update` |
| (none) | `update -Check`, `update -Apply`, `rollback` |

Capability IDs follow the names: `installation-pause`, `installation-removal`,
`installation-check`, `installation-update`. The lifecycle contract becomes
`contracts/binding/installation-lifecycle.md`. `activation list|resolve|plan` keep their
meaning (they manage the registration index, not the installation's state).

## Observed while planning

The Pixie repositories' `.agents/skills` junctions point to the 0.10 `baseline-propagation-0.10.1-r10`
packages while the selection is 0.13. Updates replaced the selection but never the native
exposure, so native discovery can run a generation older than the selected one. `update -Apply`
and `pause -All` must therefore manage the native exposure they can identify (links whose target
is a package of the installation) and report any they cannot.

## Acceptance (summary; exact criteria in the roadmap item)

Each command works from the source checkout and from an installed package, is covered by tests
on synthetic roots, keeps read-only operations available while paused, refuses unchecked updates
non-interactively, restores the previous selection on a failed apply, and never removes anything
without `-Apply`. No real installation is changed by tests.
