# Runtime transition rehearsal

Run inside the prepared Windows deployment lab. The host validates the private lab and starts each stage under its dedicated AppContainer. The phase accepts no path to a live installation. It never changes a real package, project, registration, or deployment hold.

## Required inputs

- The containment launcher must have reserved `V:` for the lab. Keep `BuildInputs` read-only for the AppContainer.
- The previous runtime under `VAW` must match `Evidence/lab-runtime-inventory.json`. Populate `BuildInputs/CandidateVAW` with the exact proposed runtime, both freeze markers and all Setup support files.
- The private registration rehearsal must have completed on 0.17. Its standalone and SDK consumer adapters supply the previous installed bytes.

```powershell
$lab = Join-Path $HOME 'VAW-Deployment-Lab'
./tests/Deployment/Lab/Transition/Invoke-Transition.ps1 -LabRoot $lab -Stage All -CandidateDirectory CandidateVAW
```

## Coverage and boundaries

Use `-CandidateDirectory FinalVAW` for the integration candidate, `ReviewedVAW` for the review revision and `ApprovedVAW` for the approved revision. Each input is a sibling directory under `BuildInputs` and receives a separate runner directory. Keep the selected input immutable until the host verifies its digest at the end of the run. The candidate check verifies that editable project and workspace policies omit both deployment aliases and the retired capability.

The rehearsal builds two synthetic workspaces with four members each. Both Codex and Claude receive packages for every member. The other two project registrations use remapped copies of the private standalone installations. All hostnames under `example.invalid` are parser fixtures. The lab has no network access. No production identity or package is imported.

The previous selector, active baseline, twelve registrations and twenty installed catalogs must survive the switch. After an intentional process exit between directory renames, a fresh process restores the old runtime from its measured copy. A second switch retains all previous packages. Only one workspace then receives freshly generated candidate packages in a distinct edition. The return path restores the exact prior runtime and selector. The checker compares the original and final health reports, catalog counts, baseline snapshot, package inventories and host-visible tree digests.

Both runtimes stay on 0.17.0.0. Separate fixtures exercise a 0.16.0.0 selector with inspection-only access. No 0.16 executable is invoked. Missing-marker probes omit protected files from new fixture directories. The original markers remain untouched. Setup coverage uses the real JSON backend, with no graphical, Bridge, publication or external provider operations. An interrupted process does not model a power failure.

During initial binding, Windows requires permission to copy the security descriptor of a replacement file. The launcher temporarily grants the lab SID `ChangePermissions` on direct files in the two synthetic governance state folders, checks unrelated paths, and removes the grant in a `finally` block. Directories and descendants receive no effective grant. The host records ACL evidence.

## Evidence

`Evidence/compatibility/<run>-summary.json` binds process receipts to the initial runtime, the staged input, the installed candidate and its verified return. Each stage has a separate raw process result and parsed report. A nonzero exit is expected only for the deliberate interruption at code 73. Use a new run after staged input changes.
