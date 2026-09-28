---
name: void-campaigns
description: Handle campaign requests while the subsystem is frozen; explain the stop and inspect historical artifacts only.
---

# Campaigns are frozen

Read the operational status in the shared campaign contract before handling a
campaign request. Campaigns are frozen by owner decision: do not create, plan,
execute, resume, or persist new campaign records, including manual workarounds.

Historical inspection is allowed. Read another agent's records under the shared
record contract; report them as historical, never as authorization or current
PASS evidence. Explain the stop and seek an explicit owner reactivation decision
before any implementation to restore campaigns. Generic workflow, continuity,
and premise capabilities remain active within their own authority boundaries.
