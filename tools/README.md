# Installed VAW tools

Open `Vaw.Setup.exe` here to manage installations, deployments and the MCP
Bridge. This directory holds installed software. Keep it outside build cleanup
and disposable test paths. Git ignores local binaries, so a cleanup that
deletes ignored files can remove an installation.

| Path under `tools/` | Purpose |
| --- | --- |
| `Vaw.Setup.exe` | Desktop application. Run `.\Vaw.Setup.exe --verify-package` to check the local copy without opening the UI. |
| `Support/`, `runtime/`, `powershell/` | Backend scripts, portable runtime and shell shipped with this build. |
| `bridge/Vaw.Bridge.exe` | MCP server started by a client with its role and VAW root. Manage it from **MCP** in Setup. |
| `vaw/windows-x64/` | Versioned packages. Runtime settings, client registrations and project review scripts may reference different versions. |
| `vaw/deployment/` | Deployment hosts selected by revision and checksum. Keep the active and previous hosts available. |
| `vaw/dotnet/` | Local SDK used for builds. |

Before removing an older package, check **Runtime settings**, MCP client
registrations, running processes and project bindings. Deployment requires a
trusted PowerShell path even when the desktop copy passes its package check.
Follow the [Setup instructions](../apps/Vaw.Setup/README.md) to refresh the
desktop copy. A normal rebuild under `apps/` leaves installed files unchanged.
