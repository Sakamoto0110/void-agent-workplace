# Project guide

Name the readers, the problem they need to solve and the first result a new
contributor can reproduce. In a workspace, explain how the members fit
together. Include prerequisites, one command to run from a clean checkout
and the expected output. Keep local settings private.

## Where to start

* Read the [roadmap](ROADMAP.md) for the intended outcome and the
  [work list](TODO.md) for accepted changes.
* Record a suspicion in [findings](FINDINGS.md). File a confirmed defect in
  [issues](ISSUES.md) with a reproducible investigation.
* Agree on [validation requirements](VALIDATION_REQUIREMENTS.md) before a
  run. Add each attempt to [validations](VALIDATIONS.md), including failures.
* Read the [changelog](CHANGELOG.md) for dated effects on users.

Keep one authoritative record per fact. A module owns its local behavior,
a project owns interactions between modules and a workspace owns interactions
between projects. Link to the owner when summarizing a result elsewhere.
Identify any members or scenarios omitted from a shared view.

## Adding a record

Copy a fenced example below its file's tracking marker without the fence.
Replace every sample value with the actual details. Pick a unique, permanent
ID and use the same spelling in the opening comment and the ID field.
Keep both block comments on lines of their own, at the left margin.
Check the heading anchors after editing links. Keep the original observation
and every attempt available when recording a different outcome.
