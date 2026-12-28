# VAW findings

Investigate each observation independently. A confirmed observation can
describe intentional behavior. Record the decision here and link the
[issue](ISSUES.md) only if the investigation establishes a defect.

<!-- vaw-tracking:1 -->

<!-- vaw:block id="VAW-FINDING-001" -->
## Workspace tracking may require Git

**Record ID:** VAW-FINDING-001

**Scope:** vaw

**Date:** 28/12/2026 00:46 -03:00

**Status:** promoted

**Observation:** The checker asks Git to list files even when tracking provides every path.

**Evidence:** The tracking example from de239be failed outside Git before reading its first record.

**Investigation:** Run the old and revised checker against the same extracted example in a new directory outside Git.

**Outcome:** confirmed-defect

**Disposition:** Preserve ordinary Git discovery and isolate explicit tracking.

**Issue:** [Tracking outside Git](ISSUES.md#tracking-outside-git)
<!-- vaw:end -->

<!-- vaw:block id="VAW-FINDING-002" -->
## Reviewed inventory may fail indexing

**Record ID:** VAW-FINDING-002

**Scope:** vaw

**Date:** 28/12/2026 00:58 -03:00

**Status:** promoted

**Observation:** The inventory accepted all declared paths but the clean snapshot could not load the search scope.

**Evidence:** The first rehearsal stopped during document class validation before indexing.

**Investigation:** Compare each manifest class with its permitted root and repeat the same snapshot preparation after correcting the mismatched declaration.

**Outcome:** confirmed-defect

**Disposition:** Preserve the template and its stable source identity. Correct the classification and check it during inventory review.

**Issue:** [Release template classification](ISSUES.md#release-template-classification)
<!-- vaw:end -->
