[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('run','status','cleanup-plan','requalify','cancel')][string]$Action,
    [Parameter(Mandatory)][string]$ActivationPath,
    [string]$RequestPath,
    [ValidatePattern('^[a-z0-9][a-z0-9_-]{0,79}$')][string]$DeploymentId,
    [string]$ProfilesPath,
    [string]$WorkplacesPath,
    [string]$RepositoryPath,
    [ValidateRange(0,86400)][int]$WaitSeconds = 0
)

$ErrorActionPreference = 'Stop'
try {
    $installedRuntime = Join-Path $PSScriptRoot 'runtime'
    $installed = Test-Path -LiteralPath $installedRuntime -PathType Container
    $runtime = if ($installed) { $installedRuntime } else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
    $options = @{Action=$Action; ActivationPath=$ActivationPath}
    if ($RequestPath) { $options.RequestPath = $RequestPath }
    if ($DeploymentId) { $options.DeploymentId = $DeploymentId }
    if ($RepositoryPath) { $options.RequestedRepositoryPath = $RepositoryPath }
    if ($installed) {
        if ($ProfilesPath -or $WorkplacesPath) { throw 'Installed deployment uses its pinned profiles and workplace definition.' }
        $packagePath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        $manifest = Get-Content -LiteralPath (Join-Path $packagePath 'void-package.json') -Raw | ConvertFrom-Json
        if (!$manifest.PSObject.Properties['workplace'] -or
            @($manifest.capabilities | Where-Object { $_.id -ceq 'workspace-deployment' -and $_.version -ceq '1' }).Count -ne 1) {
            throw 'This installed workplace package does not select workspace-deployment/1.'
        }
        $options.InstalledPackage = @{path=$packagePath;manifest=$manifest}
    }
    $options.ProfilesPath = if ($ProfilesPath) { $ProfilesPath } else { Join-Path $runtime 'profiles' }
    $options.WorkplacesPath = if ($WorkplacesPath) { $WorkplacesPath } else { Join-Path $runtime 'workplaces' }
    Import-Module (Join-Path $runtime 'src/VoidAgent.Deployment/VoidAgent.Deployment.psm1')
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds($WaitSeconds)
    do {
        $result = Invoke-VoidAgentWorkspaceDeployment @options
        $remaining = ($deadline - [DateTimeOffset]::UtcNow).TotalSeconds
        if ($Action -ne 'run' -or $remaining -le 0 -or $result.status -ne 'incomplete' -or $result.phase -ne 'integration' -or !$result.pending -or
            @($result.pending.Values | Where-Object { $_ -cnotin 'awaiting_checks','awaiting_provider' }).Count) { break }
        Start-Sleep -Seconds ([Math]::Min(60,$remaining))
    } while ($true)
    $result | ConvertTo-Json -Depth 60
    if ($Action -notin 'status','cleanup-plan' -and $result.status -notin 'completed','no_op','cancelled') { exit 1 }
    exit 0
} catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json
    exit 1
}
