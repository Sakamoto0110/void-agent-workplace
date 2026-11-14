# Production installation maintenance tracking

This is the first bounded production tracking scope for the active VAW 0.8
installation. It records the owner's actual editorial correction and adoption
preparation request; it is not a laboratory, a product migration or imported test data.

The single canonical hierarchy is [ROADMAP](ROADMAP.md) -> [TODO](TODO.md).
The two small TODO items need no TASKLIST. Future large TODOs may acquire a
selected tasklist whose tasks point to their TODO, without another scheduler.
The scope owns installation maintenance only. The existing Pixie workspace and
project planners retain every product work item, status, identity and gate.
There is no duplicated Pixie objective or new parent for an existing product task.

Record suspicions in [FINDINGS](FINDINGS.md), confirmed problems in
[ISSUES](ISSUES.md), and roadmap-level outcomes in [HISTORY](HISTORY.md), with
an optional paired human [CHANGELOG](CHANGELOG.md). Empty findings are intentional;
do not invent a suspicion for a directly confirmed problem.

Use the checker from an actively selected package, PowerShell 7, the selected VAW
repository root, this checkdocs.json and -TrackingOnly. The full absolute scope
and configuration paths are exposed in the machine's active selection receipt.
Each selected package is qualified against this scope before publication.
Existing product-owned legacy checkers remain required for their own documents.

Individual completions stay local. A whole tasklist reports to its TODO; a whole
TODO group reports to its roadmap item. Parent acceptance is separate. On reopening,
append a HISTORY correction preserving the old report ID, receiver, member IDs and
baseline before replacing the active report. Recompletion uses a new report ID.
Never rewrite an old closure, reuse its event ID, or invent historical dates.

New product/module adoption needs its own explicit scope, canonical-owner mapping,
preservation baseline and checker selection. This preparation does not convert
legacy planners, resume old workflows/checkpoints, or change any product gate.
Campaign creation, planning, execution, resume and finalizers remain frozen.

[Baseline](BASELINE.md) owns the accepted intent and boundaries.
[Evidence](EVIDENCE.md) separates confirmation, preparation and publication.

## Native route correction

The original preparation above validated explicit checker invocations. The later
native-discovery sweep identified a missing binding route. Use the dedicated
[NATIVE-GUIDE](NATIVE-GUIDE.md) and `operations/maintenance.ps1` for this scope.
The correction and its limitations are appended to HISTORY; the original entry
remains historical. Pixie profiles and their legacy planning are unchanged.
