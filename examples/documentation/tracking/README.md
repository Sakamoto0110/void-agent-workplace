# Planning and tracking example

This is synthetic example data, not executed consumer evidence. A1 has six TODO
items; only A1.2 and A1.5 require tasklists. Their child reports live on the TODO
items. The TODO group's report lives on A1. Individual tasks and TODO items have
no CHANGELOG/HISTORY entries. A0 remains active because A2 is unfinished.

FIND-001 remains a suspicion. FIND-002 links its confirmed issue without creating
another scheduler. EVENT-A1-1 connects the human changelog and agent-readable
history. HISTORY owns the closure; no third full narrative is required.

The marker starts the new-format segment. Existing files can retain legacy
content before a new segment; adoption never infers missing old timestamps or
silently reclassifies their entries. The configuration selects the entire
planning scope explicitly. An omitted file cannot prove that no child exists.

From the VAW root, after the tracking checker is available:

```powershell
pwsh -File scripts/checkdocs.ps1 -RepositoryPath . -ConfigPath examples/documentation/tracking/checkdocs.json -IncludeUntracked
```

The checker validates declared structure. It does not establish evidence truth,
complete requirement coverage or product acceptance.

B1.1 demonstrates completed child tasks with parent acceptance still pending.
Legacy finding/changelog text before the marker remains outside the new format.
HISTORY-002 preserves a retired report for reopened A2 without a new closure or
human change entry. Negative structural cases belong to the checker test suite.
