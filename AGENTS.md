# Installation maintenance

Code and documentation must be written in English.

## Explicit owner authorizations

For project work, consult `AUTHORIZATIONS.md` in the selected consumer governance
root when present. It records bounded owner-approved exceptions and one-time
decisions; project-specific destinations belong there, not in generic runtime
code. Honor a matching explicit authorization without asking for it again.
Preserve its scope, exclusions and revocation conditions. A record is not a
substitute for actual owner approval or proof of native filesystem enforcement.
Do not turn a settings exception into permission for builds, source copies,
unrelated configuration changes or push/publication.

## Installation-maintenance scope

For the installation-maintenance scope under operations/tracking/installation-maintenance,
start with PowerShell 7 and `./operations/maintenance.ps1 -Action resolve -Agent codex`.
Discover instructions using `-Action show -Name void-documentation` and verify edits
using `-Action check-docs`. Use `-Agent claude` for that adapter. Read the profile's
documentationTrackingGuide and declared native contracts for the requested work.
The entrypoint supplies the dedicated private binding; do not use a Pixie profile
or register this remote in the default machine registry. Historical old/new
checkouts share that remote identity. Product work keeps its existing owners.

Preserve previous records and campaign freezes. A native binding or successful
structural check does not authorize product implementation, resume or publication.

## Installation transitions

When `.local/installation.json` exists, run `./operations/installation.ps1` with
PowerShell 7 before installation work. It reports the selected root and revisions.
A retained copy or paused transition is an expected state, not a reason to repair
bindings. Read [the transition guide](docs/agent-transition.md), preserve pending
work and reconcile the active instructions. Never rewrite checkpoint pins, run an
automatic force bind or resume a campaign to make an old context appear current.
Product work resolves its own project profile through the selected workplace.
