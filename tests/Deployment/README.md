# Offline deployment qualification

This suite runs only in the private Windows laboratory. It does not select a live VAW package, consume a user credential or change an owner hold. Never point these fixtures at a live repository, provider or release registry. Keep evidence for every failed run.

## Inputs and identity

1. Read the [deployment plan](../../docs/deployment-1-plan.md), the [contract](../../contracts/deployment/deployment.md) and the consumer authorizations. Record the runtime and workspace identities. Use [Workspace.py](Lab/Workspace.py) with `baseline` then `clone`, passing the new absolute lab, source runtime and original workspace roots. Use `compare` with a new report name after the rehearsal. Inventory differences need explanation even if Git reports a clean tree.
2. Provision the [AppContainer boundary](Lab/Containment/README.md) and run both negative and positive tool probes. Keep the host evidence directory private. Only its `inside` subtree is writable by the test identity. Reserve `V:` temporarily. Write the returned SID as UTF-8 without BOM in `BuildInputs/lab-sid.txt`. Install offline SDK, PowerShell and Python copies and stage the verified stable snapshot, consumer and dependency cache under read-only BuildInputs. Check the stable artifacts against their own snapshot and prove the source of the historical packages separately from the Git base tips.
3. Follow the [private registration steps](Lab/Registrations/README.md). Use only laboratory identities. Stage Lab/Baseline as BuildInputs/Baseline. Within the launcher, run Build-Standalone.ps1 with `-ExpectedBase` set to the full fixture commit returned by Prepare. Preserve-Work.ps1 seeds a dirty tracked file and an untracked file after the clean control has passed. Snapshot the worktrees and refs before delivery.
4. Use the [transition tests](Lab/Transition/README.md) on an immutable candidate tree. Include all runtime dependencies, the new installed reader and both unchanged freeze markers. The launcher creates independent editions and temporary selectors, including a cold restart during replacement. Test only offline clients. Never change the actual installation index.
5. The native Windows baseline writer preserves file ACLs during replacement. Grant the test SID file-only ChangePermissions under the private rehearsal state trees for the duration of the test. Remove that grant afterwards. Never broaden directory control or grant access on a parent outside the lab.

## Hosted delivery suite

Build `tests/Deployment/Hosted/Hosted.csproj` with the offline .NET 10 SDK in an isolated copy. Run `Vaw.Deployment.HostedTests.dll` in a new writable scratch directory under the lab launcher. The tests use an ephemeral RSA key, HTTP fixtures, generated Git objects, the trusted local Git executable, a private journal and simulated feeds. The runner returns a nonzero exit on any suite failure. No credentials, repository checkout, GitHub installation or external package feed are required.

The suite checks token renewal and scope, repository and PR ownership, exact Git history, branch preservation, Actions run and job identity, failed-job retries, release drafts and immutable destinations. The four-member simulation restarts a worker during review and CI, loses merge and publication acknowledgments, changes a published release between steps, and injects stale dependency evidence. Inspect the separate [hosted qualification boundaries](../../contracts/deployment/github.md) before interpreting a passing run.

The hosted worker also exercises a four-member workspace with two retained releases whose tags predate their CI branches. It checks fresh candidate and integrated runs, late tag drift, a changed dispatch ref, prior package adoption and rollback of only the publishing members. The artifact and handoff suites use offline HTTP responses and real nested ZIPs, including ZIP64. They test delayed producers, changed attempts, input substitution, download races, public shipping identity, archive integrity and loss of a dispatch acknowledgement. These tests do not grant access to any installation.

## Repeatable coordinator suite

Build the two .NET 10 projects using the reviewed source and offline dependencies. Keep the campaign executable and its deployment library read-only for the duration of each run. Give each invocation a new session name. The executable verifies the AppContainer SID before loading a fixture.

~~~powershell
$lab = Join-Path $HOME 'VAW-Deployment-Lab'
$session = 'matrix-' + [guid]::NewGuid().ToString('N')
$binary = 'Campaign-' + $session
dotnet build tests/Deployment/Campaign -c Release -o "$lab/BuildInputs/$binary" -p:NuGetAudit=false
./tests/Deployment/Git/Invoke-GitDeliveryTests.ps1 -LabRoot $lab
$cases = @('single','green')
foreach ($group in 'A','B','C','D','E','F','G','H','J','K') {
    $limit = if ($group -eq 'J') { 13 } elseif ($group -eq 'K') { 6 } else { 10 }
    $cases += @(1..$limit | ForEach-Object { $group + $_.ToString('00') })
}
./tests/Deployment/Lab/Run-Campaign.ps1 -LabRoot $lab -Binary $binary -Session $session -Cases $cases
~~~

The fast matrix runs real leases, durable journal writes, cold process restarts and integrity checks. It substitutes deterministic fixtures for builds, Git and hosted operations. The separate Git suite uses real isolated object stores, pack transfer, compare-and-swap ref updates and merge-tree compensation. Hosted PR, CI, authorization and registry responses remain simulations throughout this suite. The local transport never uses a GitHub token.

| Tests | Coverage |
| --- | --- |
| single, green | Positive controls for project and workspace |
| A01 through G10 | The 70 cases in the plan. Some pass by refusing unsafe recovery and retaining the hold. |
| H01 through H03 | Cycle, membership, transitive invalidation, abort and supersession |
| H04 through H08 | Late red CI, recipe drift, retry exhaustion, missing approval and cancellation after a push |
| H09 and H10 | Lost integration and an externally reopened barrier during recovery |
| J01 through J04 | Failure after each integration boundary |
| J05 through J08 | Failure after each publication boundary |
| J09 through J13 | Failure after each consumer adoption, including the SDK consumer |
| K01 through K06 | Simulated CI clock, queue and execution budgets, missing checks, transient outages, integrated timeout and per-member overrides |

## Physical delivery and recovery

Use Run-Rehearsal.ps1 only after staging verified physical inputs. The standalone route uses a two-version .NET project. The workspace route requires the original four histories, four working copies, independent bare repositories, SDK consumer, actual build outputs, strict receipt pins and two functional generations. Only the test harness knows the Pixie member names.

For the Pixie route, use the staged [qualification script](Lab/Pixie/Invoke-PixieQualification.ps1) and the reviewed offline toolchain. The candidate attempt `q01` exports committed files, tests the approved release, prepares the SDK, builds Lib and Inspector, qualifies the SDK consumer, packages the Editor and checks hidden scenes. Verify the source audit, package selection, runtime probes, deliberate mixtures and stale-process evidence before accepting qualification.json. Keep recipe bytes fixed across resumes. Repackaging an unchanged Engine requires a matching commit, tree and inputs and fresh tests.

~~~powershell
$exercise = './tests/Deployment/Lab/Run-Rehearsal.ps1'
$common = @{LabRoot=$lab;Binary=$binary}
& $exercise @common -Session solo04 -Mode solo -Actions @(
    'run','rollback after/recover/git/project','rollback','rollback')
& $exercise @common -Session full01 -Mode pixie -Actions run
~~~

The first full01 invocation stops at the integrated-build gate. Inspect all four private base/full01 refs, first parents and tree identities. The old generation stays active. The independent rebuild uses the exact integrated commits and writes the i01 receipt. A missing or conflicting receipt prevents publication.

~~~powershell
./tests/Deployment/Lab/Pixie/Invoke-PixieQualification.ps1 -LabRoot $lab -Stage Integrated -Attempt i01 -EngineAttempt q01 -IntegratedBranch full01
& $exercise @common -Session full01 -Mode pixie -Actions resume
python -I -B tests/Deployment/Lab/Verify/verify.py PixieEngineWorkspace full01 --expected COMPLETED
& $exercise @common -Session full01 -Mode pixie -Actions rollback,rollback
& $exercise @common -Session mixed01 -Mode pixie -Actions @(
    'run after/merge/inspector','resume published/engine','resume published/lib',
    'resume published/inspector','resume published/editor','resume adopted/inspector',
    'rollback after/recover/git/editor','rollback','rollback')
python -I -B tests/Deployment/Lab/Verify/verify.py PixieEngineWorkspace mixed01 --repeated
~~~

The second workspace exercise uses a different branch set and independent journal. It rechecks the exact tested tree and package inputs at each integration. Each requested interruption kills the coordinator after writing a witness. The launcher requires the actual process exit and the matching witness. Restart from the same journal only. Keep the consumer barrier closed until all clients agree. The verified release slots belong to the lab. An unmanaged process can retain an old DLL, so a real installation would require a separate quiescence and restart mechanism.

## Interpretation and cleanup

For the extra native baseline regression suite, build `Lab/Baseline/GitPath` in a dedicated read-only folder and prepend it to the PATH of that isolated test process only. Git for Windows returns the physical path of a mapped drive. The test helper translates its reported root back to V and initializes a new fixture HEAD before Git takes the first lock. The real Git executable performs all repository operations. BaselinePropagation.Tests.ps1 runs without this helper. Wait for the child to exit before evaluating its receipts.

The [independent verifier](Lab/Verify/README.md) describes the required checkout inventory and the read-only host observer. Run the observer before the first interruption for independent confirmation of all seven cuts. The host process uses the actual destination state, independently of the coordinator's replay.

Correlate independent observations, native approval and propagation records, actual Git parents and trees, staged archives, effective consumer hashes and the journal chain. Machine-specific receipts stay outside the repository. Report runtime source integration, active package selection, published releases and authorization as separate decisions. Keep unresolved scopes held.

After all children exit, compare the original inventories, preserve the receipts and rollback material, unmap only the verified temporary drive, and remove only checked disposable scratch. Do not retire a checkout or a branch as part of recovery.
