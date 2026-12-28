# Validation requirements

Specify the target, inputs, expected behavior, failure cases and acceptance
criteria before execution. Give a changed requirement a new identity so
earlier attempts still point to the terms under which they ran.

```markdown
<!-- vaw:block id="NAV-REQ-001" -->
## Reopen a saved page

**Record ID:** NAV-REQ-001

**Scope:** project

**Date:** 01/05/2026 09:45 +00:00

**Target:** Saved-page selection in the guide reader.

**Scenario:** Reopen a two-page guide after saving B. Repeat after removing B.

**Expected:** Show B while it exists and A when B is absent.

**Expected failures:** A missing saved page must trigger the fallback. An empty view fails the check.

**Acceptance:** Both cases display the expected page without manual intervention.
<!-- vaw:end -->
```

<!-- vaw-tracking:1 -->
