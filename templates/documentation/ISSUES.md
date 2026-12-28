# Confirmed problems

Describe the trigger, expected behavior, observed effect and evidence for
one confirmed defect. Use `none` for a direct confirmation without a finding.
Keep scheduling in TODO. Preserve the original investigation when adding a
resolution. A fix needs both correction and verification evidence.

```markdown
<!-- vaw:block id="NAV-ISSUE-001" -->
## Missing page fallback

**Record ID:** NAV-ISSUE-001

**Scope:** project

**Date:** 01/05/2026 09:30 +00:00

**Status:** fixed

**Severity:** medium

**Problem:** Reopening a valid guide showed a blank view instead of the first page.

**Trigger:** Close on page B, remove B and reopen the guide containing A.

**Evidence:** The page lookup returned no match and left the selection empty.

**Finding:** [Empty guide](FINDINGS.md#empty-guide-after-removing-a-page)

**Report:** With both pages present, B reopened. Removing B reproduced the blank view twice. Selecting A manually restored the content.

**Resolution:** [Select the first page on a miss](TODO.md#resolve-the-saved-page-by-name). [Both cases passed](VALIDATIONS.md#reopen-a-short-guide).
<!-- vaw:end -->
```

<!-- vaw-tracking:1 -->
