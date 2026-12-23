# Portable Setup validation

Use a trusted Windows x64 package and a private scratch directory. These tests do not require an invitation, a live workspace or credentials. Run each WPF script in a new PowerShell 7 STA process. Do not point a fixture at a selected runtime.

## Workspace selection

Set `$package` to the absolute package folder and `$scratch` to a private test directory. Use new output folders for each run.

```powershell
$fixture = Join-Path $scratch 'workspace-test'
$shell = Join-Path $package 'powershell/pwsh.exe'
# The portable package is single-file. Use the assembly built from the same revision.
dotnet build apps/Vaw.Setup/Vaw.Setup.csproj -c Release -o "$scratch/setup-test" --artifacts-path "$scratch/setup-artifacts"
$assembly = Join-Path $scratch 'setup-test/Vaw.Setup.dll'
$bridge = Join-Path $package 'bridge/Vaw.Bridge.exe'
pwsh -NoProfile -File tests/Recovery/Stabilization.Tests.ps1 -Fixture $fixture
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/scope-smoke.ps1 -Fixture $fixture -AssemblyPath $assembly
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/administration-smoke.ps1 -AssemblyPath $assembly
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/artifact-report-smoke.ps1 -AssemblyPath $assembly
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/workspace-picker-smoke.ps1 -AssemblyPath $assembly
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/render-installations.ps1 -AssemblyPath $assembly -Catalog "$fixture/catalog.json" -Selection beta -OutputDirectory "$scratch/renders"
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/render-installations.ps1 -AssemblyPath $assembly -Catalog "$fixture/catalog.json" -Selection beta -Administration -OutputDirectory "$scratch/admin"
```

The administration test checks action routing, independent selection, a shared
directory containing a project ID, read-only mode and empty results. It uses
in-memory records and never runs the requested operations.

The scope test checks expansion, search, member selection and denied access without creating a database. The renderer binds saved catalog data to the actual controls. It verifies that the selected row fits at both widths and checks the policy action against the runtime version. A bitmap at 120 DPI exercises a different rendering scale. It does not test Windows display scaling, native window chrome or live pointer input. Images can contain project names and absolute paths.

## Uninstall review and recovery

Run these from the source root with the package and test assembly above.
The Python tests copy a clean packaged runtime into disposable directories.
They create their own registrations and never submit a removal to the installed runtime.

~~~powershell
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/maintenance-smoke.ps1 -AssemblyPath $assembly
& $shell -NoProfile -File apps/Vaw.Setup.Tests/workspace-links-smoke.ps1
python -B apps/Vaw.Setup.Tests/uninstall-smoke.py $package --source . --fixture-parent $scratch
python -B apps/Vaw.Setup.Tests/workspace-uninstall-smoke.py $package --source . --fixture-parent $scratch
~~~

The tests cover both uninstall modes, one confirmation for the complete workspace,
changes after review, ownership of nested governance folders, isolated projects,
skill links, stale registry mirrors and interrupted removal. Omit the source
override to exercise a matching packaged runtime directly.

## Transport and authorization

```powershell
dotnet build apps/Vaw.Setup.Tests/BridgeFixture.csproj -c Release -o "$scratch/bridge-fixture"
python -B apps/Vaw.Setup.Tests/workspace-bridge-smoke.py $bridge "$scratch/bridge-fixture/BridgeFixture.dll" --scratch $scratch
```

The workspace test uses local Git repositories, a disposable membership
guard and two real stdio peers. It checks repository selection, two-way
messaging, reconnect, disabled members, Desktop probe receipts and history.
Use `--legacy <bridge-1.0.0.exe>` to check that a pre-workspace launcher refuses
multi-repository invitations. It never sends a message to a real conversation.

```powershell
python -B apps/Vaw.Setup.Tests/smoke.py $package
```

The packaged test uses disposable Git repositories, a copy of the runtime, two MCP peers and a .NET fixture. One test pauses the copied verifier after a successful scope check and disables the scope through the normal controller. The in-flight poll must fail without changing the participant timestamp. This checks concurrent revocation without a machine-specific latency threshold. The integration test also checks that a profile revision mismatch leaves the receipt, locator and changed definition intact.

## Local CLI discovery

Use the Windows Codex and Claude Code executables on PATH or in Setup's per-user search paths. These tests write temporary client profiles. Use a private test home without credentials. No model request or real conversation is required.

```powershell
& $shell -NoProfile -File apps/Vaw.Setup.Tests/mcp-control-smoke.ps1 -SetupAssembly $assembly -BridgeExecutable $bridge
python -B apps/Vaw.Setup.Tests/native-client-smoke.py $bridge
```

The controller test checks registration ownership, name collisions, removal, both distribution paths and the exposed MCP tools. The native test checks the Codex app-server inventory and Claude Code connection health. Neither test drives Claude Desktop. A successful handshake does not establish chat membership or permission to exchange messages.

### Regression for invitation scope discovery

During the two-repository desktop qualification, both directions exchanged
messages but `bridge_connect` returned `project: null`. A participant could
mistake its starting checkout for the complete scope or assume every workspace
member was included. `workspace-bridge-smoke.py` exercises the MCP response
with a standalone project and workspace selections of one, two and four
repositories. Two peers entering different repositories must see identical
authorized sets. A subsequent invitation for another repository must not
change what those peers see when reconnecting.

## Bridge 1.3 regression suite

Use the published single-file Bridge, the matching Setup assembly and the
fixture DLL built above. Run in new scratch directories. Set `$prior` to a
trusted 1.2.0 executable to seed a previous-version join. Omit the entire
`--previous $prior` option when only the current server is available.

~~~powershell
$helper = Join-Path $scratch 'bridge-fixture/BridgeFixture.dll'
python -B apps/Vaw.Setup.Tests/protocol-smoke.py $bridge $helper --scratch $scratch
python -B apps/Vaw.Setup.Tests/bridge-lifecycle-smoke.py $bridge $helper --previous $prior --scratch $scratch
python -B apps/Vaw.Setup.Tests/paired-chat-smoke.py $assembly $bridge --scratch $scratch
& $shell -NoProfile -File apps/Vaw.Setup.Tests/session-folders-smoke.ps1 -AssemblyPath $assembly
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/bridge-lifecycle-smoke.ps1 -AssemblyPath $assembly -RenderDirectory "$scratch/bridge-layout"
& $shell -NoProfile -STA -File apps/Vaw.Setup.Tests/bridge-agent-sync.ps1 -AssemblyPath $assembly -BridgePath $bridge
& $shell -NoProfile -File apps/Vaw.Setup.Tests/bridge-extension-smoke.ps1 -AssemblyPath $assembly -BridgeExecutable $bridge -Scratch "$scratch/extension"
& $shell -NoProfile -File tests/Recovery/BridgeMaintenance.Tests.ps1 -SetupAssembly $assembly -Bridge $bridge -Fixture "$scratch/maintenance"
~~~

Protocol and lifecycle tests use independent real stdio processes. The latter
runs the production guard script with a synthetic local activation catalog.
It kills a test peer, delays a verifier past a wait deadline and verifies that
the next client receives the unread request. The launcher test uses CLI doubles
with isolated user data. The STA tests exercise WPF controls without an
interactive desktop or real chats. The Desktop bundle test extracts the binary
and verifies tool discovery, without installing it into a user profile.

The agent synchronization test keeps the Bridge offscreen and starts two
stdio servers against a temporary repository and database. The actual timer
must detect invitations, participants, an active wait, a complete exchange
and closure by the agent without losing the selected pairing. It also
exercises the main window polling methods and checks that changing the
status text preserves the existing MCP card and menu availability.
