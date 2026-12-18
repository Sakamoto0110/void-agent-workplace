# Installed VAW tools

Double-click **`Build.bat`** in this folder to run `Build.ps1` with Windows
PowerShell 5.1. The window waits for a keypress after success or failure.
Use a clean Windows x64 Git clone in a permanent directory outside `.local`
without links or junctions. From a terminal at the clone root, run the following
command for the same build.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Build.ps1
```

The execution policy applies to this process only. If your shell already
allows local scripts, `.\tools\Build.ps1` also works. Git must be on `PATH`.
The build checks the Git revision, publishes three self-contained executables,
verifies the package and selects the local deployment host. Open `Vaw.Setup.exe`
here to manage installations, deployments and the MCP Bridge.

| Path under `tools/` | Purpose |
| --- | --- |
| `Vaw.Setup.exe` | Desktop application. Run `.\Vaw.Setup.exe --verify-package` to check the local copy without opening the UI. |
| `Support/`, `runtime/`, `powershell/` | Backend scripts, portable runtime and shell shipped with this build. |
| `bridge/Vaw.Bridge.exe` | MCP server started by a client with its role and VAW root. Manage it from **MCP** in Setup. |
| `vaw/deployment/win-x64/Vaw.Deployment.Agent.exe` | The single deployment host. The runtime checks its source revision and SHA-256 against the active selector. |
| `vaw/dotnet/` | Local SDK cache, used when an appropriate SDK is missing. |
| `vaw/desktop-files.json` | Checksums of the installed Setup, Bridge, support scripts and bundled runtime. |

## Dependencies

Setup requires its own portable [PowerShell 7.6.9](https://github.com/PowerShell/PowerShell/releases/tag/v7.6.9)
even if a different PowerShell is on `PATH`. The bootstrap verifies the
download with SHA-256 and checks the installed files before reuse.
It uses the local .NET 10 SDK or an installed stable .NET 10 SDK on `PATH`.
If neither is available it downloads the Windows x64 SDK 10.0.405 from
Microsoft and checks its SHA-512 against the value pinned from the
[.NET 10 release metadata](https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/10.0/releases.json).
SDK selection is confined to the build process.

To supply the archives yourself, pass `-PowerShellArchive` and `-DotNetArchive`
with paths to the corresponding ZIPs. The same checks apply. A verified local
PowerShell or the cached SDK 10.0.405 takes precedence over its archive.
NuGet restore still needs a package source or a populated cache.

## Updating a clone

Close Setup and any clients running the installed Bridge, then rerun the
build after pulling changes. Keep private data outside the packaged directories.
The build checks the installed files against the inventory and stops on
unexpected changes. On the first update of an older installation without an
inventory, it preserves the previous desktop files in
`recovery/tooling-legacy.zip`. If an update is interrupted, inspect
`recovery/tooling-update/` and `registry/deployment-host/current.json`
before retrying.

Use `powershell/pwsh.exe` in **Runtime settings** and `bridge/Vaw.Bridge.exe`
in MCP client registrations. The [host installer](../operations/Install-DeploymentHost.ps1)
preserves the previous binary and its selector in
`recovery/deployment-host/previous/` under the VAW root. No client runs that copy.
Review installations that pin the previous host digest before deploying.
Building leaves deployment approvals, MCP registrations and project settings
unchanged. The build owns `.local/build-tools/` only for its duration. If that
directory already exists, the build stops and preserves its contents.
Avoid deleting ignored files under `tools/`. A normal rebuild under `apps/`
leaves installed files unchanged.
