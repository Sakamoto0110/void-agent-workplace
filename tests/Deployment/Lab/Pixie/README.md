# Pixie release rehearsal

Use this Windows fixture only with the deployment laboratory. The script starts
product code in the zero-capability AppContainer. It does not manage installations,
production refs, credentials, registrations or publishing. Generation B includes
deliberately incompatible test-only product code and must stay in the lab.

## Prepare the inputs

Use the containment procedure and the approved lab root under the current
user's home. Provision a read-only `BuildInputs` tree, a private writable
`Evidence/inside` tree, a host-only `Evidence/pixie` tree, four disposable
independent clones and corresponding lab-only bare remotes. The active
`V:` alias must resolve to this same lab. Give the AppContainer Modify rights
on the separate `PixieTemporary` subdirectory. MSVC canonicalizes every
ancestor of a missing destination. The scratch alias allows this without
granting access to home-directory ancestors or host evidence.

Before granting read-only input access, stage the following files.

- Use `Stage-NuGetInputs.ps1` on the host with `-WorkspaceRoot`, `-LabRoot`
  and optionally `-PackageCache`. It reads existing restore metadata and
  copies the authenticated third-party archives. No Pixie package is admitted
  from that cache. It requires the local dependencies and restore metadata
  already present on the qualifying Windows machine.
- Stage `qualify.py` and `Probe.cs` as `BuildInputs/PixieRecipe`. The host
  launcher compares both with the checked-out files on every invocation.
- Stage the matching .NET SDK 10.0.403, PowerShell 7 and Python 3.15 in
  `BuildInputs/dotnet`, `BuildInputs/pwsh` and `BuildInputs/python`. The
  native fixture also expects VS 18 Community, MSVC 14.52.37025, the Windows
  10.0.26100.0 SDK, the developer CRT and a hidden OpenGL 4.5 context.
- Supply the five complete generation 4 payloads under `BuildInputs/Stable`
  using the artifact IDs in `snapshot.json`. Include the approved
  `sdk-consumer` sources and the authenticated
  `consumer-v4/baseline-sdk-consumer.exe` compiled with the original MSVC
  tuple. Generation A is re-exercised as archived. Rebuilding it with today's
  incompatible compiler tuple would change that evidence.

## Run a candidate

Start in PowerShell 7 in this script directory. Use a fresh attempt identifier
for each candidate. The initial preparation creates lab commits for exact
package dependencies and a three-step Editor, Inspector, Lib contract.

```powershell
$lab = Join-Path $HOME 'VAW-Deployment-Lab'
$run = @{ LabRoot = $lab; Attempt = 'q01'; TimeoutSeconds = 10800 }
./Invoke-PixieQualification.ps1 @run -Stage All
```

For individual stages run `Prepare`, `Stable`, `Lib`, `Inspector`, `Engine`,
`Consumer`, `Editor`, `HiddenScene` and `Verify` in that order. `ArchiveA`
can materialize the prior generation early. A previous independently
completed native build of exactly the same Git revision and toolchain may
replace `Engine` via `-Stage ImportEngine -EngineAttempt m01`. It must pass
the artifact and SDK checks again. `StageSdk` permits early downstream work
while native tests are outstanding and cannot satisfy `Verify` on its own.

The NMake path uses the generated CMake compilation database to run independent
MSVC translation units concurrently. NMake retains target dependencies,
linking, installation and the original post-build commands. The SDK consumer
also executes the exact generated payload staging script independently and
compares the resulting DLL set twice. The Editor uses the unmodified GLFW
verifier under isolated PowerShell 7 because the hard-coded Windows PowerShell
host is inaccessible. A per-catalog MSBuild import binds the returned hash
to the original target and verifies the catalog and library bytes again.
Each managed restore resolves the offline inputs, then repeats in locked mode.
The source audit reports regenerated NuGet locks separately from Git content.

## Recheck integration and recovery

The integrated path requires all four lab remotes to have the given
`refs/heads/base/` suffix. It rejects an unrelated head or changed tree.
It re-exports the exact integrated commits, builds the managed projects,
recomposes the SDK from the retained native units, runs both native suite
configurations, builds the C++ consumer, and exercises the Editor again.

```powershell
./Invoke-PixieQualification.ps1 -LabRoot $lab -Attempt i01 -Stage Integrated -EngineAttempt q01 -IntegratedBranch full01
./Invoke-PixieQualification.ps1 -LabRoot $lab -Attempt i01 -Stage ProbeB
./Invoke-PixieQualification.ps1 -LabRoot $lab -Attempt i01 -Stage ProbeA
```

Each probe prints a `PROBE ` JSON line containing actual managed assembly
hashes, observed SDK identity, provider path and the native entity lifecycle.
The two launches exercise the selected retained generation. The caller must
independently check which generation is active. Running a probe does not
change a selector or establish a real-world publication.

Inspect `Evidence/inside/pixie/<attempt>/qualification.json`. File references
in the summary are relative to the lab root. Each generation lists exact Git
objects, artifacts, dependencies, consumed packages, tests and probes.
`commands.json` indexes raw output and command receipts, including failed
attempts. Host launch receipts are kept outside the child under
`Evidence/pixie`. The caller must pin the final evidence independently.

The negative receipt tests old Lib and Inspector assemblies inside the new
Editor, the old SDK against the new catalog pin, the new C++ binary against
the old DLL, and a different archive with the same package version. It also
holds a live consumer open across a private selector change. A functional
entity lifecycle can survive a mismatched loader identity. Reject that mix
and the still-running stale consumer independently of process exit status.
