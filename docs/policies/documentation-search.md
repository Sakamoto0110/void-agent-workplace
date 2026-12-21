# VAW documentation search boundary

**Document ID:** documentation-search
**Revision:** 2

## Approved sources

The [owner review](../research-pilot.md#owner-review) covers VAW alone.
The [manifest](../search-scope.json) lists the exact documents in the
laboratory. The default is exclusion. A newly tracked file still needs an
entry. Each workspace member needs its own authorized scope. A missing
optional member must be visible to the reader. Losing access removes its
results immediately, including exact matches.

Read declared guides, contracts, decision records, schemas and public
policies. A handoff additionally requires a matching decision ID, revision,
section and normalized source digest. Keep only references for code,
legacy guides and time-sensitive observations. Never follow a link to
expand this scope. Keep private decisions, conversations, credentials,
measurement files, exports, builds, dependency copies and caches outside it.

## Migrate an existing VAW document

1. Keep the source in place. Compare the tracked paths in `docs/`,
   `contracts/` and `schemas/` with the manifest using
   [the inventory check](../../tests/DocumentationInventory.Tests.ps1).
   This check reads names only for undeclared files. A mismatch requests
   review and leaves the search boundary unchanged.
2. Classify the source before admitting it. Preserve the source ID across
   moves. Give reports evidence authority and mark historical material
   explicitly. A shared decision can have a human guide and a validated
   agent handoff. A navigation link never authorizes its target.
3. Keep the three configuration files `docs/search-scope.json`,
   `docs/checkdocs.json` and `contracts/storage/layout.json` outside FTS.
   These files control selection, validation and storage. An additional
   exclusion requires an explicit disposition in the inventory check.
4. Commit the reviewed selection. Run the [snapshot procedure](../search-review.md#reproduce-the-review)
   against that clean revision. Verify coverage, unchanged refresh,
   bilingual queries and retrieval. A private snapshot describes only
   its pinned sources. It cannot follow subsequent edits in the checkout.

## Authority and freshness

A contract governs its interface. A decision explains the rationale.
Plans and qualification reports retain their historical context. Read each
verdict together with its limitations and evidence. A successful check in
one section cannot resolve a partial result in another. A search hit alone
cannot authorize a write, deployment or a change in access.

Refresh inventory when source bytes, identity, revision, working state or
permissions change. Until the refresh, withhold affected entries. Report
missing or stale scope alongside the remaining matches.
