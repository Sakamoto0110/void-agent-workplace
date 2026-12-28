# Findings

Keep the observation, hypothesis and investigation separate. Start with
`open` and `pending`, and say what to check next. An inconclusive result
stays open. For a dismissal, confirmed behavior or a documented limitation,
retain the original evidence and explain the decision. Promote a confirmed
defect by linking to its issue and keep the return link on the issue.

```markdown
<!-- vaw:block id="NAV-FINDING-001" -->
## Empty guide after removing a page

**Record ID:** NAV-FINDING-001

**Scope:** project

**Date:** 01/05/2026 09:15 +00:00

**Status:** promoted

**Observation:** Removing the last visited page left a blank view on reopening.

**Evidence:** The guide still listed the first page, which opened when selected manually.

**Investigation:** I suspected a missing guide. A fresh two-page guide failed only when I removed the saved page.

**Outcome:** confirmed-defect

**Disposition:** Reproduced the missing fallback and recorded the trigger in the issue.

**Issue:** [Missing page fallback](ISSUES.md#missing-page-fallback)
<!-- vaw:end -->
```

<!-- vaw-tracking:1 -->
