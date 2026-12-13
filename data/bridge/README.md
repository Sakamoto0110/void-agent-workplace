# MCP bridge history

VAW Setup writes the SQLite history snapshot `history.sqlite` here when the
operator selects **Save SQLite snapshot**. The active database is under
`.local/setup-bridge` in the same VAW checkout. The reviewed snapshot is the
versionable copy. The initial snapshot is empty. Later snapshots include message text only for pairings with text
retention enabled.
