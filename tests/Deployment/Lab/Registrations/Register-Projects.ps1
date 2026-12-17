[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('Register','Install','Verify')][string]$Action)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot\Require-Lab.ps1"
. "$PSScriptRoot\Layout.ps1"

function Read-LabJson([string]$File) {
    Get-Content -LiteralPath $File -Raw | ConvertFrom-Json -AsHashtable
}

function Invoke-VawJson([string]$Command,[string[]]$Params,[int[]]$ValidExits=@(0)) {
    $result = & pwsh -NoProfile -NonInteractive -File $Command @Params 2>&1
    $code = $LASTEXITCODE
    if ($code -notin $ValidExits) { throw "$Command $Params failed ($code). $result" }
    return ($result -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
}

function Get-SourceFingerprint([string]$Path) {
    $expected = [IO.Path]::Combine($env:VAW_LAB_PHYSICAL_ROOT,$Path.Substring(3))
    $actual = & "$env:ProgramFiles\Git\cmd\git.exe" -C $Path rev-parse --show-toplevel
    if ($LASTEXITCODE -or $actual.Replace('/','\') -ne $expected) { throw "Physical path mismatch at $Path." }
    $translated = git -C $Path rev-parse --show-toplevel
    if ($LASTEXITCODE -or $translated.Replace('/','\') -ne $Path) { throw "Git alias mismatch at $Path." }
    $refs = @(git -C $Path show-ref --head)
    if ($LASTEXITCODE) { throw "Cannot verify refs at $Path." }
    $index = (Get-FileHash -LiteralPath "$Path\.git\index" -Algorithm SHA256).Hash
    return @($refs) + $index
}

$runtime = 'V:\VAW'
$version = (Read-LabJson "$runtime\version.json").version
if ($version -cne '0.17.0.0') { throw 'Expected the isolated VAW 0.17 runtime.' }
foreach ($freeze in 'worktree-closure','workspace-deployment') {
    if (!(Test-Path -LiteralPath "$runtime\policies\frozen-capabilities\$freeze" -PathType Leaf)) {
        throw "Missing protection $freeze."
    }
}
$registryPath = "$runtime\registry\activations.json"
$existing = @{}
if (Test-Path -LiteralPath $registryPath) { $existing = (Read-LabJson $registryPath).activations }
foreach ($id in $existing.Keys) {
    if ($id -cne $workspaceId -and !$projects.Contains($id)) { throw "Unrecognized registration $id." }
}
$activate = "$runtime\Activate.ps1"
$command = "$runtime\vaw.ps1"
$report = [ordered]@{ action=$Action; version=$version; workspace=$workspaceId; projects=[ordered]@{} }
if ($Action -eq 'Register' -and !$existing.Contains($workspaceId)) {
    $created = Invoke-VawJson $activate @('-Type','Workspace','-Root',"V:\$workspace",'-ActivationId',$workspaceId,'-RegisterOnly')
    if ($created.members.Count -ne 4) { throw 'Expected exactly four workspace members.' }
}
if ($Action -eq 'Verify') { . "$PSScriptRoot\Verify-Packages.ps1" }
foreach ($id in $projects.Keys) {
    $root = "V:\$($projects[$id])"
    $state = "$root\.governance\state"
    $start = Get-SourceFingerprint $root
    $member = Test-WorkspaceMember $id
    $params = @('-Type','Project','-Root',$root,'-ActivationId',$id)
    if ($member) { $params += @('-WorkspaceOwnerId',$workspaceId) }
    if ($Action -eq 'Register' -and !$existing.Contains($id)) {
        $null = Invoke-VawJson $activate ($params + @('-RegisterOnly','-ProfileId','local-project'))
    }
    $locator = Read-LabJson "$state\activation.json"
    $registration = (Read-LabJson $registryPath).activations[$id]
    $identity = Read-LabJson "$root\.governance\profile.json"
    $profile = Read-LabJson "$runtime\profiles\$id\profile.json"
    if ($registration.activationPath -ine "$state\activation.json" -or
        ($member -and $registration['workspaceId'] -cne $workspaceId) -or
        (!$member -and $registration['workspaceId']) -or
        $locator.id -cne $id -or $locator.projectPath -ine $root -or $locator.infrastructureRoot -ine $runtime -or
        $identity.id -cne $id -or $identity.profileId -cne $id -or $identity.infrastructureRoot -ine $runtime -or
        $profile.id -cne $id -or !$profile.allowLocalBinding -or $profile.acceptedRemoteIdentities.Count) {
        throw "Invalid identity for $id."
    }
    $result = [ordered]@{ root=$root; member=$member; revision=$profile.revision; head=$start[0] }
    if ($Action -eq 'Install' -and !(Test-Path -LiteralPath "$state\project-setup.json")) {
        $installed = Invoke-VawJson $activate ($params + @('-Local','-ProfileId',$id))
        if ($installed.status -cne 'completed') { throw "Incomplete setup for $id." }
    }
    if ($Action -ne 'Register') {
        $setup = Read-LabJson "$state\project-setup.json"
        if ($setup.status -cne 'completed' -or $setup.profileId -cne $id -or $setup.bindingKind -cne 'local' -or
            $setup.remoteIdentity -or $setup.adapters.Count -ne 2) { throw "Unexpected setup for $id." }
        $result.setup = $setup.status
        if ($Action -eq 'Verify') { $result.adapters = Test-InstalledPackages $id $root $setup }
    }
    if (Compare-Object $start (Get-SourceFingerprint $root)) { throw "Refs or staged files changed at $root." }
    $report.projects[$id] = $result
}
if ((Read-LabJson $registryPath).activations.Count -ne 7) { throw 'Expected exactly seven lab registrations.' }
$report | ConvertTo-Json -Depth 12
