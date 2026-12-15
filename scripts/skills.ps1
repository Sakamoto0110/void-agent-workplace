[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateSet('list', 'show')][string]$Action,
    [string]$Name,
    [ValidateSet('codex', 'claude')][string]$Agent,
    [string]$RepositoryPath = (Get-Location).Path,
    [string]$BindingsPath,
    [string]$ProfilesPath,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
try {
    if (($Action -eq 'show' -and [string]::IsNullOrWhiteSpace($Name)) -or ($Action -eq 'list' -and $Name)) {
        throw 'Usage: vaw.ps1 skills list | vaw.ps1 skills show <name>.'
    }
    $runtimeRoot = Join-Path $PSScriptRoot 'runtime'
    $installed = Test-Path -LiteralPath $runtimeRoot -PathType Container
    $root = if ($installed) { $runtimeRoot } else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
    Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1') -Force
    Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
    Import-Module (Join-Path $root 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    if ($installed) {
        if ($ProfilesPath) { throw 'Installed discovery uses its pinned profiles; -ProfilesPath is source-only.' }
        $ProfilesPath = Join-Path $root 'profiles'
        if (-not $BindingsPath) {
            $BindingsPath = Get-VoidAgentDefaultBindingsPath -RuntimePath (Join-Path $PSScriptRoot '../runtime.json')
        }
        $packagePath = Join-Path $PSScriptRoot '../../void-package.json'
        $package = Get-Content -Raw -LiteralPath $packagePath | ConvertFrom-Json
        if ($Agent -and $Agent -cne [string]$package.agentId) { throw 'Requested agent differs from the installed package agent.' }
        $Agent = [string]$package.agentId
    }
    if (-not $Agent) { throw 'Specify -Agent codex or -Agent claude when using the source checkout.' }
    if (-not $ProfilesPath) { $ProfilesPath = Join-Path $root 'profiles' }
    $resolve = @{ RepositoryPath = $RepositoryPath; ProfilesPath = $ProfilesPath; CompatibilityScope = 'Common' }
    if ($BindingsPath) { $resolve.BindingsPath = $BindingsPath }
    $binding = Resolve-VoidAgentBinding @resolve
    $lifecycle = Get-VoidAgentActivationRestrictions -Path $binding.repositoryRoot -RuntimeRoot $root
    if ($lifecycle.removed -or ($Name -and !$lifecycle.skillsEnabled)) {
        [pscustomobject]@{status=$(if ($lifecycle.removed) { 'activation_deleted' } else { 'skills_disabled' })
            message='VAW skills are unavailable for this activation.'; skills=@()} | ConvertTo-Json
        exit 9
    }
    if ($binding.status -cne 'bound_scoped') {
        $binding | ConvertTo-Json -Depth 12
        $codes = @{ remote_required = 3; binding_required = 4; binding_ambiguous = 5; profile_revision_mismatch = 6; profile_remote_mismatch = 7; profile_incompatible = 8 }
        if ($codes.ContainsKey([string]$binding.status)) { exit $codes[[string]$binding.status] }
        exit 1
    }
    $result = Get-VoidAgentSkills -ProfilePath $binding.profilePath -Agent $Agent -Name $Name -InfrastructureRoot $root `
        -SuppressSkills:(!$lifecycle.skillsEnabled) -IncludeSelection
    $policy = Get-VoidAgentOwnerPolicy -Path $binding.repositoryRoot -RuntimeRoot $root
    $hidden = @(foreach ($skill in $result.skills) {
        $reasons = @($policy.effective | Where-Object {
            $_ -ieq "block$Agent" -or $_ -ceq "hide/$Agent/$($skill.name)" -or
                ($_.StartsWith('deny/') -and $_.Substring(5) -cin $skill.capabilityIds)
        })
        if ($reasons.Count) { @{name=$skill.name; rules=$reasons} }
    })
    if ($Name -and $hidden.Count) { throw "Skill '$Name' is blocked by owner policy: $($hidden[0].rules -join ', ')." }
    $result.skills = @($result.skills | Where-Object { $_.name -cnotin @($hidden | ForEach-Object { $_.name }) })
    $result | Add-Member -NotePropertyName suppressedByPolicy -NotePropertyValue $hidden
    $result | Add-Member -NotePropertyName lifecycle -NotePropertyValue $lifecycle
    $result | Add-Member -NotePropertyName bindingCompatibility -NotePropertyValue $binding.compatibility
    $availability = @(Get-VoidAgentCapabilityAvailability -CompositionPath $binding.compositionPath -RemoteIdentity $binding.remoteIdentity -HasGit -InfrastructureRoot $root |
        Where-Object id -CIn $result.capabilityIds)
    $result | Add-Member -NotePropertyName capabilities -NotePropertyValue $availability
    if ($Json) { $result | ConvertTo-Json -Depth 20 }
    else {
        "Profile: $($result.profileId)/$($result.profileRevision) | Agent: $Agent"
        'Binding compatibility: common requirements only; task routes must be checked before their operations.'
        if (!$lifecycle.skillsEnabled) { 'Skill discovery is disabled for this activation.' }
        foreach ($entry in $hidden) { "Hidden: $($entry.name) ($($entry.rules -join ', '))" }
        if ($lifecycle.paused) { 'Managed operations are paused for this activation.' }
        if (-not $result.complete) { 'Result: incomplete; inspect the diagnostics below before using an affected skill.' }
        if ($Action -eq 'list') {
            foreach ($skill in $result.skills) { "$($skill.name) [$($skill.scope)] - $($skill.description)" }
        }
        else {
            $skill = $result.skills[0]
            "Path: $($skill.path)"
            $skill.content
            'Declared contracts (read those needed by the requested operation; no operations are executed):'
            foreach ($contract in $skill.contracts) {
                "$($contract.id) [read=$($contract.read), write=$($contract.write)]: $($contract.path)"
                foreach ($schema in $contract.schemaPaths) { "  Schema: $schema" }
            }
        }
        foreach ($diagnostic in $result.diagnostics) {
            "Diagnostic [$($diagnostic.code)] $($diagnostic.name): $($diagnostic.message)"
        }
    }
    exit 0
}
catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
}
