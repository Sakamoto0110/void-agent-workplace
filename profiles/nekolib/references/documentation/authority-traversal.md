# Documentation authority traversal

Use each source only for the facts it owns:

1. Current source and project files establish implementation, targets,
   dependencies, build, and package behavior.
2. Compiled assemblies establish actual public API; accepted manifests under
   `eng/public-api/` establish the reviewed stable baseline.
3. Current policies and the module `REFERENCE.md` establish the intended
   documented contract.
4. `ROADMAP.md` establishes direction, intentions, guardrails, and freezes.
5. `TODO.md` establishes formally promoted work, ordering, gates, and
   completion.
6. Tests, runtime scenarios, package probes, and evidence records demonstrate
   bounded claims.
7. Migrations and changelogs describe consumer transition.
8. History and audits preserve chronology and rationale at their baselines.
9. Findings, proposals, and historical agent guidance are non-normative leads.

If current source and a normative reference conflict, record the exact conflict
and stop for disposition. If an accepted API baseline conflicts with the
assembly, stop as an API mismatch. Never update an accepted baseline
automatically.
