[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)][ValidateSet('Project', 'Workspace')][string]$Type,
    [Parameter(Mandatory)][string]$Root,
    [switch]$ResolveOnly,
    [switch]$RegisterOnly,
    [ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$ActivationId,
    [ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$WorkspaceOwnerId,
    [switch]$Relocate,
    [string[]]$Adapter,
    [string[]]$Capability,
    [string[]]$ExcludedSkill,
    [string]$ProfileId,
    [string]$ProfileRevision,
    [string]$ProfilesPath,
    [string]$BindingsPath,
    [string]$RemoteName,
    [switch]$Local,
    [string]$CodexDestination,
    [string]$ClaudeDestination,
    [switch]$ReplaceAdapters
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$activity = $null
$activityState = 'Failed'

try {
    if (($Adapter -or $Capability -or $ExcludedSkill -or $Local) -and ($Type -ne 'Project' -or $RegisterOnly)) {
        throw 'Adapter, capability, and local binding selections apply to full standalone project activation.'
    }
    Import-Module (Join-Path $PSScriptRoot 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    if (!$ResolveOnly) {
        . (Join-Path $PSScriptRoot 'src/VoidAgent.Activation/Activity.ps1')
        $activity = @{Runtime=$PSScriptRoot; Operation="Activate $Type"; Target=$Root; EventId=[Guid]::NewGuid().ToString('N')}
        Write-VawActivityEvent @activity -State 'Running'
    }
    $layout = Resolve-VoidAgentGovernanceLayout -Type $Type -Root $Root
    if (!$ResolveOnly) {
        $lifecycle = Get-VoidAgentActivationRestrictions -Path $layout.root -RuntimeRoot $PSScriptRoot
        if ($Type -eq 'Project' -and !$RegisterOnly) {
            Assert-VoidAgentPackagePolicy -RuntimeRoot $PSScriptRoot -Path $layout.root -Agents $Adapter -Capabilities $Capability -Replace:$ReplaceAdapters
        }
        if ($lifecycle.deleting) { throw 'Finish the pending activation deletion before registering again.' }
    }
    $status = 'ready'
    if ($ResolveOnly) {
        $status = 'resolved'
    } elseif (-not $layout.governanceExists) {
        if ($PSCmdlet.ShouldProcess($layout.governancePath, 'Initialize governance directory')) {
            # A concurrent creator must not turn an existing folder into VAW property.
            New-Item -Path $layout.governancePath -ItemType Directory -ErrorAction Stop | Out-Null
            $layout = Resolve-VoidAgentGovernanceLayout -Type $Type -Root $layout.root
            $status = 'initialized'
        } else {
            $status = 'would_initialize'
        }
    }
    $result = [ordered]@{
        status = $status
        type = $layout.type
        root = $layout.root
        governancePath = $layout.governancePath
        governanceExists = $layout.governanceExists
        infrastructureRoot = $PSScriptRoot
        members = @($layout.members)
    }
    if (!$ResolveOnly -and $layout.governanceExists -and
        $PSCmdlet.ShouldProcess($layout.governancePath,'Register local activation paths')) {
        $registration = @{
            Type=$layout.type; Root=$layout.root
            InfrastructureRoot=$PSScriptRoot; Relocate=$Relocate
        }
        if ($ActivationId) { $registration.Id = $ActivationId }
        if ($Type -eq 'Project' -and $status -eq 'initialized') { $registration.CreatedGovernance = $true }
        if ($WorkspaceOwnerId) { $registration.WorkspaceOwnerId = $WorkspaceOwnerId }
        if ($Type -eq 'Project' -and $ProfileId) {
            $registration.DefinitionId = $ProfileId
            if ($ProfilesPath) { $registration.DefinitionRoot = $ProfilesPath }
        }
        $installProject = $Type -eq 'Project' -and !$RegisterOnly -and
            $PSCmdlet.ShouldProcess($layout.root,'Bind, install and validate the selected project adapters')
        # A moved locator must point at the new checkout before profile resolution.
        if (!$installProject -or $Relocate) {
            $result.activation = Register-VoidAgentLocalActivation @registration
        }
        if ($installProject) {
            Import-Module (Join-Path $PSScriptRoot 'src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1')
            $install = @{RepositoryPath=$layout.root; Adapter=$Adapter; ReplaceAdapters=$ReplaceAdapters; Register=$true}
            if ($status -eq 'initialized' -and !$Relocate) { $install.CreatedGovernance = $true }
            if ($ActivationId) { $install.ActivationId = $ActivationId }
            if ($WorkspaceOwnerId) { $install.WorkspaceOwnerId = $WorkspaceOwnerId }
            foreach ($name in 'Capability','ExcludedSkill','ProfileId','ProfileRevision','ProfilesPath','BindingsPath','RemoteName','Local','CodexDestination','ClaudeDestination') {
                if ($PSBoundParameters[$name]) { $install[$name] = $PSBoundParameters[$name] }
            }
            $applied = Invoke-VoidAgentProjectActivationPlan @install
            $result.activation = $applied.activation
            $result.setup = $applied.setup
            $result.status = $result.setup.status
        }
        $lookup = & (Join-Path $PSScriptRoot 'vaw.ps1') activation resolve $result.activation.id | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or $lookup.status -cne 'resolved') {
            throw "VAW could not resolve the registered activation '$($result.activation.id)'."
        }
        $result.resolution = $lookup
    }
    [pscustomobject]$result | ConvertTo-Json -Depth 8
    if ($result.status -eq 'incomplete') { exit 1 }
    $activityState = 'Completed'
    exit 0
}
catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
} finally {
    if ($activity) { Write-VawActivityEvent @activity -State $activityState }
}
