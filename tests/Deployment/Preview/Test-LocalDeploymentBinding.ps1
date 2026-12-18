# Synthetic catalogs only. No host, credentials, real registrations or writers.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ScratchDirectory)
$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
Import-Module "$source/src/VoidAgent.Activation/VoidAgent.Activation.psm1" -DisableNameChecking
$base=[IO.Directory]::CreateDirectory((Join-Path $ScratchDirectory ([guid]::NewGuid().ToString('N')))).FullName
$vaw=Join-Path $base 'runtime'
$work=Join-Path $base 'suite'
$solo=Join-Path $base 'solo'
$registry=[IO.Directory]::CreateDirectory((Join-Path $vaw 'registry/deployment')).FullName
$catalog=@(
    @{id='suite';type='workspace';root=$work;status='resolved';registered=$true;infrastructureRoot=$vaw}
    @{id='solo';type='project';root=$solo;status='resolved';registered=$true;infrastructureRoot=$vaw;profileId='solo'}
    foreach ($name in 'core','app') {
        @{id=$name;type='project';profileId=$name;ownerId='suite';ownerRoot=$work;status='resolved'
            registered=$true;root=(Join-Path $work $name);infrastructureRoot=$vaw}
    }
)
$checks=[Collections.Generic.List[string]]::new()
function Assert-LocalBinding([string]$Name,[string]$Root,[string]$Expected,[string]$Owner='') {
    $state=Get-VoidAgentDeploymentBinding -InfrastructureRoot $vaw -Path $Root -Catalog $catalog
    if ($state.state -cne $Expected -or ($Owner -and $state.ownerId -cne $Owner)) { throw "Failed $Name" }
    $checks.Add($Name)
}
Assert-LocalBinding 'unbound' $work 'unbound'
foreach ($id in 'solo','suite') {
    $record=New-VoidAgentDeploymentBinding -InfrastructureRoot $vaw -Id $id -Catalog $catalog
    [IO.File]::WriteAllText((Join-Path $registry "$id.json"),($record|ConvertTo-Json -Depth 8))
}
Assert-LocalBinding 'workspace' $work 'bound' 'suite'
Assert-LocalBinding 'standalone' $solo 'bound' 'solo'
Assert-LocalBinding 'inherited' $catalog[2].root 'bound' 'suite'
$rejected=$false
try { $null=New-VoidAgentDeploymentBinding -InfrastructureRoot $vaw -Id 'app' -Catalog $catalog } catch { $rejected=$true }
if (!$rejected) {throw 'Independent member binding accepted'}
$checks.Add('independent member blocked')
$catalog[2].profileId='changed'
Assert-LocalBinding 'profile drift' $work 'stale'
$catalog[2].profileId='core'
$catalog[3].root=Join-Path $base 'moved'
Assert-LocalBinding 'sibling moved' $catalog[2].root 'stale'
$catalog=$catalog[0..2]
Assert-LocalBinding 'member removed' $work 'stale'
[IO.File]::WriteAllText((Join-Path $registry 'suite.json'),'{}')
Assert-LocalBinding 'invalid decision' $work 'stale'
Assert-LocalBinding 'independent owners' $solo 'bound' 'solo'
@{status='passed';checks=$checks}|ConvertTo-Json -Compress
