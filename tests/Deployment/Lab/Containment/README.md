# Windows rehearsal boundary

Run the host scripts from trusted source in 64-bit PowerShell 7 on Windows. Keep the source checkout, host inventory, receipts and verifier outside the write access of all participants. The only supported laboratory is `VAW-Deployment-Lab` under the signed-in user's profile. Reserve drive V for the duration of one campaign. Windows creates a dedicated AppContainer profile. The runner never uses the owner's Claude, GitHub, Codex or NuGet profile as the child's home.

## Initialization

Create empty participant directories on the same local volume and prepare reviewed offline tools in `BuildInputs`. Resolve and check every path, including the evidence destination. No executable in the lab should be running during provisioning. An existing unrelated drive V prevents provisioning. This example grants only the named paths.

```powershell
$lab = Join-Path $HOME 'VAW-Deployment-Lab'
$boundary = Join-Path $PWD 'tests/Deployment/Lab/Containment'
$participants = 'VAW','PixieEngineWorkspace','StandaloneProject','GitRemotes','GitHubSimulator',
                'PackageRegistry','Recovery','.local','Evidence\inside'
$roots = @($participants | ForEach-Object { Join-Path $lab $_ })
& "$boundary/Initialize-LabAccess.ps1" -LabRoot $lab -Paths $roots -ReadOnlyPaths "$lab/BuildInputs"
& "$boundary/Test-LabIsolation.ps1" -LabRoot $lab
& "$boundary/Test-LabToolchain.ps1" -LabRoot $lab
```

The host retains `Evidence/containment`. Create it before running the tests. The initializer always provisions a private child home in `Containment/Child`. The optional `ReplacementFilePaths` accepts only designated private state directories under a writable participant. It grants files the additional permission needed by Windows to retain ACLs during native file replacement. Prefer the temporary, restored permissions in the registration harness for routine registration exercises.

## Execution and interpretation

Pass physical host paths for the executable and working directory. Use the V drive alias inside child arguments when PowerShell needs to enumerate ancestors.

```powershell
$run = & "$boundary/Invoke-LabProcess.ps1" -LabRoot $lab -WorkingDirectory "$lab/VAW" `
    -FilePath "$lab/BuildInputs/pwsh/pwsh.exe" -PassThru -TimeoutSeconds 60 `
    -ArgumentList @('-NoProfile','-NonInteractive','-Command','Get-Location')
if ($run.TimedOut -or $run.ExitCode) { throw $run.StdErr }
```

The launcher creates a suspended process with a zero-capability token, restricts inherited handles to the three pipes, places the process in a kill-on-close job and verifies its SID and capabilities before resuming it. It replaces inherited environment data and isolates writable settings and caches. Only trusted test orchestration should construct command lines, environment overrides and stdin. Windows system resources readable by AppContainers and application-private OS storage remain subject to native Windows rules.

The negative probes exercise denied writes and reads against inert files, attempted junction traversal, accidental environment inheritance, timeout and a loopback connection bracketed by positive host controls. The test checks host filtering services and the absence of a loopback exemption. It sends no traffic to a public endpoint. The Git toolchain test uses a local object bundle and guarded reference updates. MSYS transport and some compiler coordination pipes are unavailable in this AppContainer.

Close all child processes and finish dependent inspections before the host runs `Disconnect-LabDrive.ps1 -LabRoot $lab`. It checks the alias target and removes only that mapping. It preserves the laboratory, Windows identity and evidence for a future rehearsal.
