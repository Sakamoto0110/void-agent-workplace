# Private Bridge history

This directory formerly held an empty example database. Leave it free of
SQLite files. New installations keep the live database at `mcp/bridge.sqlite`
under the selected VAW runtime.

In [VAW Setup](../../apps/Vaw.Setup/README.md#pair-codex-and-claude),
**Save SQLite snapshot** writes a filtered export to `mcp/exports/history.sqlite`.
The export can include retained message text. Keep it private and out of Git.
Use a separate [recovery backup](../../docs/stabilization-017.md#authority-and-recovery)
to restore the live database.
