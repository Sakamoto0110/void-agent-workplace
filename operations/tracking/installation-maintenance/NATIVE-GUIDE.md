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

SelectionPath is a qualification override for a reviewed selection inside this
installation. Ordinary operation uses the default .local/maintenance/active.json.
The wrapper rejects foreign repository selections, altered packages/registry or
configuration pins. It exposes read/check actions only; it grants no write authority.

## Selection changes

When `.local/installation.json` exists, the maintenance entry first checks
installation discovery. A retained installation returns the selected active root
and refuses normal maintenance there. Preserve pending work and follow
[transition guidance](../../../docs/agent-transition.md). Inspection of historical
records does not authorize cross-version continuation or new writes in a retained copy.
