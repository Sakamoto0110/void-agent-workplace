[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ProfilePath
)

$modulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Adapters\VoidAgent.Adapters.psm1'
Import-Module $modulePath -Force

try {
    $result = Test-VoidAgentAdapterRegistry -ProfilePath $ProfilePath
    $result | ConvertTo-Json -Depth 10
    if ($result.Valid) {
        exit 0
    }
    exit 1
}
catch {
    [pscustomobject]@{
        valid = $false
        errors = @($_.Exception.Message)
    } | ConvertTo-Json -Depth 5
    exit 1
}
