#Requires -Version 7.3
[CmdletBinding(DefaultParameterSetName='Search')]
param(
    [Parameter(Mandatory)][string]$InstallationId,
    [string]$RuntimeRoot,
    [Parameter(Mandatory)][string]$Review,
    [Parameter(Mandatory, ParameterSetName='Search')][string]$Query,
    [Parameter(Mandatory, ParameterSetName='List')][switch]$ListBlocks,
    [Parameter(Mandatory, ParameterSetName='Block')][string]$Scope,
    [Parameter(Mandatory, ParameterSetName='Block')][string]$RecordId
)
. "$PSScriptRoot/Invoke-Instance.ps1"
switch ($PSCmdlet.ParameterSetName) {
    'Search' { Invoke-VawInstance -Action find @PSBoundParameters }
    'List' {
        if (!$ListBlocks) { throw 'Specify -ListBlocks to list record pointers.' }
        $null = $PSBoundParameters.Remove('ListBlocks')
        Invoke-VawInstance -Action blocks @PSBoundParameters
    }
    'Block' { Invoke-VawInstance -Action read-block @PSBoundParameters }
}
