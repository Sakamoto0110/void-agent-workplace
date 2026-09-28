# NekoLib extraction

NekoLib is the first external project profile and the proof that agent
infrastructure can be removed from a target repository without losing project
knowledge.

## Observed source boundary

The baseline at NekoLib commit `67934bebe391ad0776b87037c4f8bb0032d2a84b`
contains 25 directly agent-owned tracked files: 3,034 lines and 159,153 bytes.
They divide into:

- 13 Codex skill and metadata files;
- 5 Claude documentation-skill files;
- `AGENTS.md` plus three Claude guidance files; and
- 3 shared infrastructure seeds: the agent documentation contract, skill
  registry, and skill verifier.

Additional current NekoLib documentation, schemas, ignore rules, indexing, and
verification code reference that infrastructure. Historical records also name
agents and prior validation commands; those records are provenance, not active
adapter dependencies.

No direct agent-owned file is included by a project, solution, build, or NuGet
packaging input.

## Extraction rule

Do not copy the current tree verbatim and then delete it from NekoLib.

- Project facts currently mixed into `AGENTS.md` must first be reconciled with
  NekoLib's human-readable authoritative documentation.
- Agent procedures become external profile or adapter content.
- Generic registry, parity, binding, and verification mechanics become shared
  infrastructure.
- Historical records remain factual unless a separate history rewrite is
  explicitly authorized.
- NekoLib integration references are removed only after both Codex and Claude
  can resolve and use the external profile.

## Gates

1. **Complete:** prove remote-based binding without modifying NekoLib.
2. **Complete:** extract a read-only NekoLib profile that routes current
   authority and suspends itself when required project paths disappear.
3. **Complete:** move operational skills behind shared tool adapters. Six
   Codex procedures were extracted from the source baseline and documentation
   uses the shared external contract with Codex/Claude role emphasis.
   Installation is validated only in isolated temporary roots; ongoing source
   parity is deliberately not a dependency.
4. **Complete:** reconcile mixed project facts and remove active repository
   coupling.
5. **Complete:** validate a clean NekoLib clone with and without the external
   infrastructure.

## Gate 4 reconciliation

Current project-wide working agreements that remained valid were reconciled
into NekoLib's human-readable `docs/development.md`. Historical handoff text
from the former `AGENTS.md` and Claude guidance files was not promoted when it
was stale, baseline-bound, or already owned by current references and history.

All 25 directly agent-owned tracked files were removed from NekoLib. Its active
documentation indexes, schema, work-campaign example, repository-layout guide,
ignore rules, and documentation verifier no longer depend on external agent
files, registries, or adapters. Historical records may still name the tools or
paths that produced their original evidence; those names are provenance, not
active coupling.

Existing machine-local Claude runtime files remain outside version control via
the checkout's local Git exclude file. That protection is local machine state,
not content required by a clean clone. The external NekoLib profile is pinned
at revision 4 and routes shared working agreements through
`docs/development.md`.

## Gate 5 validation

Gate 5 ran on Windows on 2026-09-07 against a fresh clone of NekoLib branch
`codex/void-agent-extraction` at commit
`f355dd2620d5ed41a4efc9f1354fcd9673297c7b`.

Without Void Agent Workplace:

- the clone contained none of the 25 removed agent-owned files and remained
  clean after validation;
- `eng/verify-docs.ps1` passed under PowerShell 7 and Windows PowerShell 5.1;
- `eng/verify-premises.ps1` and `git diff --check` passed;
- the complete Release solution build passed with 202 known warnings and zero
  errors; and
- all 1,787 solution tests passed with zero failures and zero skips.

With Void Agent Workplace:

- a fresh authenticated clone of the private infrastructure repository at
  commit `4414013500c8c2a320447c79a4ea57a531e9938b` resolved the NekoLib clone as
  profile `nekolib` revision 4;
- binding, adapter, and decoupling suites passed 14, 20, and 190 assertions;
- isolated installation produced eight Codex skills and two Claude skills;
- the installed resolver independently returned the same bound profile; and
- both clean clones remained unchanged. The temporary infrastructure clone and
  isolated adapter roots were removed after validation.

This gate establishes clean-clone source, documentation, build, test, binding,
adapter-installation, and decoupling evidence. It does not add package,
interactive UI, provider, hardware, runtime-scenario, soak, or publication
evidence for NekoLib product behavior.

## Post-extraction platform topology

After Gate 5, Void adopted a capability-first topology. NekoLib profile revision
5 first composed the generic platform capabilities exercised by the synthetic
`sample` fixture. Revision 6 adds the independent four-component versioning
capability. The profile retains its project-specific native skills and authority
routes. This later platform work does not alter the historical Gate 5 evidence
above, which remains correctly recorded against profile revision 4.

The new generic validation boundary contains no NekoLib names, paths, policies,
or fixtures. NekoLib remains a named integration and decoupling test only.
