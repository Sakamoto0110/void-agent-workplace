# Enroll existing installation owners for inspection only. This command cannot
# authorize an operation, configure a host, or create an installation.
[CmdletBinding()]
param([Parameter(Mandatory)][string[]]$Id, [switch]$Apply)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$runtime=Split-Path $PSScriptRoot -Parent
Import-Module "$runtime/src/VoidAgent.Activation/VoidAgent.Activation.psm1" -DisableNameChecking
. "$runtime/src/VoidAgent.Filesystem/Storage.ps1"
$folder=Join-Path $runtime 'registry/deployment'
if ($Apply) { Assert-VawWritableGeneration $runtime }
foreach ($p in (Split-Path $folder -Parent),$folder) {
    if ((Test-Path -LiteralPath $p) -and
        ((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Linked deployment registry.'
    }
}
$catalog=@(Get-VoidAgentScopeCatalog -InfrastructureRoot $runtime)
$plans=@(foreach ($name in ($Id | Sort-Object -Unique)) {
    $record=New-VoidAgentDeploymentBinding -InfrastructureRoot $runtime -Id $name -Catalog $catalog
    $path=Join-Path $folder "$name.json"
    $present=Test-Path -LiteralPath $path
    if ($present) {
        $selected=Get-VoidAgentDeploymentBinding -InfrastructureRoot $runtime -Path $record.root -Catalog $catalog
        if ($selected.state -cne 'bound') { throw "Review the existing local binding for $name before replacing it." }
    }
    @{record=$record;path=$path;present=$present}
})
foreach ($plan in $plans) {
    $state=if ($plan.present) { 'unchanged' } else { 'preview' }
    if ($Apply -and !$plan.present) {
        [void][IO.Directory]::CreateDirectory($folder)
        $temp=Join-Path $folder ([guid]::NewGuid().ToString('N')+'.tmp')
        try {
            [IO.File]::WriteAllText($temp,($plan.record | ConvertTo-Json -Depth 8))
            [IO.File]::Move($temp,$plan.path)
        } finally {
            if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
        }
        $state='created'
    }
    [pscustomobject]@{owner=$plan.record.ownerId;mode=$plan.record.mode;members=@($plan.record.members.id)
        state=$state;path=$plan.path;canMutate=$false}
}
