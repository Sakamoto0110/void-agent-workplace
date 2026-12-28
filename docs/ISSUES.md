# VAW confirmed issues

Keep the report with its owner. Acceptance into the [task register](TODO.md)
is a separate decision.

<!-- vaw-tracking:1 -->

<!-- vaw:block id="VAW-ISSUE-001" -->
## Tracking outside Git

**Record ID:** VAW-ISSUE-001

**Scope:** vaw

**Date:** 28/12/2026 00:46 -03:00

**Status:** fixed

**Severity:** medium

**Finding:** [Workspace tracking may require Git](FINDINGS.md#workspace-tracking-may-require-git)

**Problem:** A workspace with independent Git members and a plain root could not validate an explicit tracking selection.

**Trigger:** Run checkdocs with TrackingOnly at a root outside any Git checkout.

**Report:** The initial discovery step called git ls-files before discarding its output. That step terminated on a non-repository even though the checker already had the selected documents.

**Evidence:** The baseline exited with code 1. The revised script checked nine documents and 23 entries with zero problems on the same extracted fixture.

**Resolution:** Skip enumeration only for explicit tracking. Keep path, link, required document and record checks. Full discovery still requires Git.

To reproduce, extract the tracking example, checker and its documentation
and filesystem modules from revision `de239be` into a new directory outside
Git. Pass that directory to `-RepositoryPath`, use the extracted
`examples/documentation/tracking/checkdocs.json` and set `-TrackingOnly`.
Repeat with the revised [checker](../scripts/checkdocs.ps1).
<!-- vaw:end -->

<!-- vaw:block id="VAW-ISSUE-002" -->
## Release template classification

**Record ID:** VAW-ISSUE-002

**Scope:** vaw

**Date:** 28/12/2026 00:58 -03:00

**Status:** fixed

**Severity:** high

**Finding:** [Reviewed inventory may fail indexing](FINDINGS.md#reviewed-inventory-may-fail-indexing)

**Problem:** A single class mismatch prevented creation of a fresh VAW search snapshot.

**Trigger:** Run the DataLab search command with the changelog template classified as doc under contracts.

**Report:** The inventory checked path coverage and uniqueness. The reader also requires a compatible class. The release template was the only doc outside the documentation root. Index preparation rejected the whole selection before reading any blocks.

**Evidence:** Changing the one class to contract let the same selection enter indexing. The [inventory test](../tests/DocumentationInventory.Tests.ps1) now rejects the previous combination.

**Resolution:** Keep the original [template](../contracts/changelog/changelog-template.md), path, authority and ID. Use its correct contract class without expanding the document reader's privileges.
<!-- vaw:end -->
