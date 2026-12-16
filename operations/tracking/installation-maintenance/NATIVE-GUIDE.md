# Native maintenance route

This guide belongs to the selected VAW installation-maintenance scope.
Use `operations/maintenance.ps1` from that repository root with PowerShell 7.
The entrypoint resolves the dedicated vaw-maintenance profile and private registry,
then invokes native package discovery or the checker selected by the profile.

```powershell
./operations/maintenance.ps1 -Action resolve -Agent codex
./operations/maintenance.ps1 -Action list -Agent codex
./operations/maintenance.ps1 -Action show -Name void-documentation -Agent codex
./operations/maintenance.ps1 -Action check-docs -Agent codex
```

The same actions support `-Agent claude`. Resolve returns the canonical authority
paths for this scope, plus maintenanceContext with the exact selected package,
private registry, configuration and guide. Read the discovered native skill and
its contracts before editing. This is native discovery, not a copied skill body.

The registry is private because old and new checkouts share a Git remote identity.
Default machine bindings and the four independent Pixie bindings are unchanged.
Never substitute a Pixie profile for maintenance, auto-register a missing profile,
change remotes, or point this entrypoint at the retained old installation.

The selected configuration still owns exactly the existing maintenance documents.
Preserve old entries and links. Append HISTORY corrections; completed groups get
one report and any later recompletion gets a new ID. Parent acceptance is separate.
Product planners, old workflow provenance and all campaign freezes remain intact.

New installations use `installations/maintenance/active.json`. The version 2
selector pins the original version 1 receipt in its private edition directory.
The inventory retains the original absolute names as labels. The reader opens
both adapters and the dedicated binding inside the selected edition, then checks
the local tracking configuration. It refuses conflicting selectors, unlisted
members, altered pins and ineligible adapters before running either package.

A legacy installation still uses `.local/maintenance/active.json`. Keep the old
root intact for recovery. Never copy its selector beside the new selector.
`-SelectionPath` is a qualification override within the installation.
The four actions are read-only. They grant no authority to resume or deploy.

## Maintain the roadmap overview

Use the [roadmap](ROADMAP.md) to show what each phase lets an operator do, how to
verify it, and what remains open. Keep the Mermaid diagram and summary table
above the tracking marker. Draw an arrow for a real prerequisite and name the
step it blocks when the rest of the phase can start independently. A dotted arrow
can point to an optional experiment with a question and a decision criterion.

When an entry changes, update its overview row in the same edit. Read the status
from the tracked entry. Label a planned version as a target and use dates for
recorded events. Keep the stable level-two Work ID headings and put phase titles,
acceptance criteria, and verification summaries under lower-level headings. Link
to evidence for each reported result and to the TODO item for open work. State
where a check ran, what it demonstrated, and any limits on coverage. Link to
the release when an artifact has been published.

## Selection changes

When an installation selector exists in `installations/` or the legacy
`.local/` directory, the maintenance entry first checks installation discovery. A retained installation returns the selected active root
and refuses normal maintenance there. Preserve pending work and follow
[transition guidance](../../../docs/agent-transition.md). Inspection of historical
records does not authorize cross-version continuation or new writes in a retained copy.
