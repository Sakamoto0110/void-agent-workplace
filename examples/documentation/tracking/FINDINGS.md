# Synthetic findings

## Legacy observation

**Status:** confirmed

The old contract confirmed an observation, not a defect. Its original identifier
and date were not recorded. This fixture leaves both unknown.

<!-- vaw-tracking:1 -->

## FIND-001

**Record ID:** FIND-001
**Scope:** sample
**Status:** open
**Observation:** A repeated synthetic request may emit a duplicate completion report.
**Evidence:** [Observation](EVIDENCE.md#observation)
**Disposition:** Investigate; the suspected duplicate is not a confirmed problem or scheduled work.

## FIND-002

**Record ID:** FIND-002
**Scope:** sample
**Status:** promoted
**Observation:** A synthetic report omitted the completed work identifier.
**Evidence:** [Confirmation](EVIDENCE.md#confirmation)
**Disposition:** The fixture classifies this as a confirmed problem.
**Issue:** [ISSUE-001](ISSUES.md#issue-001)
