# Private registration rehearsal

After containment is ready, stage the prior VAW runtime, the isolated Pixie workspace and the two-file SDK consumer. Reserve an empty `StandaloneProject` folder for the generated console fixture.

```powershell
$lab = Join-Path $HOME 'VAW-Deployment-Lab'
foreach ($phase in 'Prepare','Register','Install','Verify') {
    ./tests/Deployment/Lab/Registrations/Invoke-LabRegistration.ps1 -LabRoot $lab -Action $phase
}
```

`Prepare` creates two isolated Git histories from the declared fixture files. `Register` creates six project identities with private definitions and a workspace container for four members. `Install` selects local bindings and both adapters for each project. `Verify` resolves the workspace, checks the exact member set, invokes each project check and reads each installed agent catalog. Package ownership stays with the six projects in this rehearsal. The separate transition suite exercises selected workspace editions.

The launcher allows only the prepared lab and its private AppContainer. Inside the child, Git for Windows reports physical paths for the mapped drive. The path adapter translates three repository discovery outputs only when they refer to the lab, preserving all other arguments and exit codes. Verification compares translated and physical roots.

Windows file replacement requires temporary `ChangePermissions` on direct files of the synthetic activation registry during registration and the six private governance state folders during setup. The launcher records the ACLs, checks sentinel directories, removes the grant on completion or error and verifies restoration. Reports are under `Evidence/registrations`.
