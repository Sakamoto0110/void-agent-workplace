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

<!-- vaw:block id="VAW-ISSUE-003" -->
## Standalone review missed changed command bytes

**Record ID:** VAW-ISSUE-003

**Scope:** vaw

**Date:** 01/01/2027 02:59 -03:00

**Status:** fixed

**Severity:** high

**Finding:** none

**Problem:** A standalone update could retain its review token after an installed command changed.

**Trigger:** Preview an update for two adapters. Change only one command file, leaving the package manifest, capability list and runtime locator unchanged. Review the same choices again.

**Report:** At `de6e25d` the [update regression](../apps/Vaw.Setup.Tests/update-smoke.py) observed the same token after appending one comment to the installed command. Selected metadata did not identify all files being retained or copied.

**Evidence:** The same regression now observes a different token for both an installed command change and a source module change. Applying the old token fails without changing the selected receipt. Restoring the original bytes reproduces the original token.

**Resolution:** Include the complete installed adapter trees, the selected profile and replacement sources in the [review fingerprint](../src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1). Refuse linked inputs. The comparison detects drift since review and still requires trusted source inputs.
<!-- vaw:end -->

<!-- vaw:block id="VAW-ISSUE-004" -->
## Release guide inventory

**Record ID:** VAW-ISSUE-004

**Scope:** vaw

**Date:** 01/01/2027 03:00 -03:00

**Status:** fixed

**Severity:** medium

**Finding:** none

**Problem:** The declared documentation inventory missed the private RC2 guide and the Setup navigation reference pointed at an obsolete line.

**Trigger:** Compare tracked documents with the [search scope](search-scope.json) and locate the referenced heading in the [Setup guide](../apps/Vaw.Setup/README.md#resume-or-end-a-conversation).

**Report:** The [inventory check](../tests/DocumentationInventory.Tests.ps1) rejected one undeclared document. Its path check could not detect an out-of-date pointer to an existing document.

**Evidence:** The corrected inventory covers 129 tracked paths, including three control files. The Setup reference now resolves to the original heading.

**Resolution:** Declare the historical candidate guide and the stable release guide, refresh the line reference and retain the reference-only treatment of application sources.
<!-- vaw:end -->
