# Documentation self-review

Before declaring one module boundary complete, verify that:

- every required surface and directory exists;
- metadata and stable IDs satisfy the current schema;
- local links and anchors resolve with repository casing;
- one normative technical reference owns the boundary;
- portals remain pointer-only and route to their canonical target;
- historical records retain their baseline, body, chronology, and provenance;
- findings and proposals are not presented as current facts or scheduled work;
- validation evidence is not presented as contract;
- current technical claims match source and project files;
- compiled public API is referenced rather than manually duplicated;
- requirements follow architecture and risk, while evidence records only what
  actually ran;
- gaps, exclusions, and supersession are explicit;
- inherited validation profiles were not weakened silently;
- `HISTORY.md` remains chronological and append-only;
- no product/API change, roadmap promotion, freeze change, or adjacent boundary
  was absorbed without authorization; and
- another registered adapter can understand the result without tool-specific
  context.

Run the documentation verifier and diff hygiene checks. Run skill/profile
verification when an adapter, registry, or shared contract changed. Report
source, build, test, API, runtime, interactive, package, and release evidence as
separate layers, including the layers not run.
