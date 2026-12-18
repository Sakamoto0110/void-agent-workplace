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
| `vaw/deployment/win-x64/Vaw.Deployment.Agent.exe` | The single deployment host. The runtime checks its source revision and SHA-256 against the active selector. |
| `vaw/dotnet/` | Local SDK used for builds. |

Use `powershell/pwsh.exe` in **Runtime settings** and `bridge/Vaw.Bridge.exe`
in MCP client registrations. The [host installer](../operations/Install-DeploymentHost.ps1)
preserves the previous binary and its selector in
`recovery/deployment-host/previous/` under the VAW root. No client runs that copy.
Follow the [Setup instructions](../apps/Vaw.Setup/README.md) to refresh the
desktop copy. A normal rebuild under `apps/` leaves installed files unchanged.
