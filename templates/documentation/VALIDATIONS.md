# Validation attempts

Append one dated record for each run, including retries. Link the requirement
and copy its expected result. Give enough detail to replay the run without
private paths, credentials, logs or user data. Use `partial` for incomplete
coverage and `failed` for a failed check. State the gaps in both cases.
Use `passed` only when every criterion was exercised and met.

```markdown
<!-- vaw:block id="NAV-RUN-001" -->
## Reopen a short guide

**Record ID:** NAV-RUN-001

**Scope:** project

**Date:** 01/05/2026 10:15 +00:00

**Requirement:** [Reopen a saved page](VALIDATION_REQUIREMENTS.md#reopen-a-saved-page)

**Environment:** Offline reader with a new profile and two synthetic pages.

**Revision:** sample-reader-2

**Tree state:** clean

**Seed:** none

**Replay:** Create A and B, open B, close and reopen. Close again, delete B and reopen.

**Expected:** Show B while it exists and A when B is absent.

**Actual:** The first reopen displayed B. The second displayed A.

**Evidence:** The visible page titles and selected navigation items agreed in both runs.

**Result:** passed

**Gaps:** none
<!-- vaw:end -->
```

<!-- vaw-tracking:1 -->
