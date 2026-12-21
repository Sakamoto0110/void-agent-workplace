# Seed a fresh "lab-admin-<id>" session with Campaign.dll <session> B06+suspend
# in the AppContainer, then pass that session and the same pinned build here.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath,[Parameter(Mandatory)][string]$ExpectedSid,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$CampaignSha256,
    [Parameter(Mandatory)][ValidatePattern('(?-i)\Alab-admin-[a-z0-9][a-z0-9-]{0,53}\z')][string]$Session,
    [ValidatePattern('(?-i)\ACampaign[a-z0-9-]*\z')][string]$Binary='Campaign',
    [switch]$ExerciseActions,[string]$Images)
$ErrorActionPreference = 'Stop'
if ($env:VAW_DEPLOYMENT_LAB -cne 'V:\' -or $env:USERNAME -cne 'VawLab' -or
    $env:GIT_ALLOW_PROTOCOL -cne 'file' -or $ExpectedSid -cnotmatch '^S-1-15-2-(\d+-){6}\d+$') {
    throw 'The explicit deployment lab binding is missing.'
}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Security.Principal;
public static class DeploymentTokenProbe
{
    [DllImport("advapi32.dll")]
    static extern bool GetTokenInformation(IntPtr h, int kind, IntPtr data, int n, out int size);
    public static bool IsBound(string expected) {
        using var identity = WindowsIdentity.GetCurrent();
        var ptr = Marshal.AllocHGlobal(1024);
        try {
            return GetTokenInformation(identity.Token,29,ptr,1024,out _) && Marshal.ReadInt32(ptr)==1 &&
                GetTokenInformation(identity.Token,30,ptr,1024,out _) && Marshal.ReadInt32(ptr)==0 &&
                GetTokenInformation(identity.Token,31,ptr,1024,out _) &&
                new SecurityIdentifier(Marshal.ReadIntPtr(ptr)).Value==expected;
        } finally { Marshal.FreeHGlobal(ptr); }
    }
}
'@
if (![DeploymentTokenProbe]::IsBound($ExpectedSid)) { throw 'Expected a zero-capability, isolated test identity.' }
. (Join-Path $PSScriptRoot 'DeploymentPanel.ps1')
. (Join-Path (Split-Path -Parent $AssemblyPath) 'Support/setup-deployment.ps1')
Initialize-DeploymentPanelTest $AssemblyPath
$store = "V:\Recovery\campaigns\$Session\B06"
$target = @{id='pixie'; root="$store\workspace"; type='workspace'; status='resolved'; skillsEnabled=$true}
$viewRequest = @{operation='deployment-view'; id=$target.id; path=$target.root; key='test-1'}
$gateway = {
    param($verb,$id,$key,$digest)
    if ($key -cne 'test-1' -or $id -cne 'pixie' -or $verb -cnotin 'view','retry','resume','abort','rollback') {
        throw 'Unexpected deployment test operation.'
    }
    if ($verb -ceq 'view') { $digest = '-' }
    $exe = 'V:\BuildInputs\dotnet\dotnet.exe'
    $dll = "V:\BuildInputs\$Binary\Campaign.dll"
    Assert-SetupDeploymentPath $exe
    Assert-SetupDeploymentPath $dll
    if ((Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash -ine $CampaignSha256) {
        throw 'The pinned campaign assembly changed.'
    }
    $answer = & $exe $dll admin $verb $Session $key $digest 2>&1
    if ($LASTEXITCODE) { throw ($answer -join [Environment]::NewLine) }
    $response = ($answer -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 64 -DateKind String
    # Only this pinned AppContainer simulator supplies a writable view.
    $response.canMutate = $response.held -is [bool] -and !$response.held
    $response.hostedExecution = 'simulated'
    $response
}
$backend = {
    param($r)
    $script:report = Invoke-SetupDeployment -Request $r -Target $target -InspectionOnly $false -StoreRoot $store -TestGateway $gateway
    return $script:report
}
$panel = New-DeploymentPanelTest $target $false $backend
# The dependent Editor does not start when Inspector fails this stage.
Assert-DeploymentOverview $panel -EditorCi Pending
$first = $script:report
Assert-DeploymentTest ($first.state.status -ceq 'CI_FAILED' -and $first.verified -and !$first.state.releases.Count -and
    $first.state.prior.generation -eq 41 -and !$first.state.selectedGeneration) 'Expected the unchanged, verified prior generation.'
Assert-DeploymentTest (!$panel.FindName('Abort').IsEnabled -and $panel.FindName('Retry').IsEnabled) 'Invalid CI controls.' $panel
$action = $viewRequest.Clone()
$action.operation='deployment-action'
$action.verb='abort'
$action.digest=$first.digest
Assert-DeploymentBlocked { & $backend $action } 'operation unavailable'
Assert-DeploymentBlocked { Invoke-SetupDeployment $action $target $true $store $gateway } 'owner hold'
Assert-DeploymentBlocked { Invoke-SetupDeployment $action $target $false $store } 'owner hold'
Invoke-DeploymentButton $panel Rollback
Assert-DeploymentTest ($script:requests.Count -eq 1 -and $script:summary.Contains($first.digest) -and
    $script:summary.Contains('editor') -and $script:summary.Contains('engine')) 'Cancelled rollback did not preview the exact scope.'
if ($Images) {
    Assert-SetupDeploymentPath $Images
    [void][IO.Directory]::CreateDirectory($Images)
    for ($i=0; $i -lt 6; $i++) {
        $panel.FindName('Pages').SelectedIndex=$i
        Save-DeploymentSurface $panel "$Images\page-$i.png"
    }
}
$evidence = [ordered]@{status='passed'; case='B06'; session=$Session; failed=$first.digest; prior=$first.state.prior.generation;
    preview=$first.preview.project; abortBlocked=$true; holdEnforced=$true; cancelledWithoutEffects=$true}
if ($ExerciseActions) {
    $script:approve=$true
    Invoke-DeploymentButton $panel Retry
    $after = $script:report
    Assert-DeploymentTest ($after.state.status -ceq 'COMPLETED' -and $after.verified -and
        $after.digest -cne $first.digest -and $after.state.retries -eq 1) 'CI retry failed.' $panel
    $action.verb='rollback'
    Assert-DeploymentBlocked { & $backend $action } 'operation unavailable'
    Assert-DeploymentBlocked { & $gateway rollback pixie test-1 $first.digest } 'Stale or disabled control'
    Assert-DeploymentTest ($panel.FindName('Rollback').IsEnabled -and !$panel.FindName('Abort').IsEnabled) 'Missing completed-state recovery.' $panel
    Invoke-DeploymentButton $panel Rollback
    $last = $script:report
    Assert-DeploymentTest ($last.state.status -ceq 'ROLLED_BACK' -and $last.verified -and
        $script:summary.Contains($after.digest) -and $last.digest -cne $after.digest) 'Rollback verification failed.' $panel
    $evidence.promoted=$after.digest
    $evidence.staleRevisionDenied=$true
    $evidence.restored=$last.digest
    $evidence.events=$last.events.Count
}
$evidence | ConvertTo-Json -Depth 6 -Compress
