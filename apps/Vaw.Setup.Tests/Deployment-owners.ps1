# Cross-check the actual portable backend after resolving enrolled installations.
# Only status and deployment-view are used. No writer, credentials or actions.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$PackageRoot,
      [Parameter(Mandatory)][string]$RuntimeRoot,
      [Parameter(Mandatory)][string[]]$Id)
$ErrorActionPreference='Stop'
$shell=Join-Path $PackageRoot 'powershell/pwsh.exe'
$backend=Join-Path $PackageRoot 'Support/setup-backend.ps1'
Import-Module "$RuntimeRoot/src/VoidAgent.Activation/VoidAgent.Activation.psm1" -DisableNameChecking
foreach ($name in $Id) {
    $target=Get-VoidAgentLocalActivation -InfrastructureRoot $RuntimeRoot -Id $name
    if ($target.status -cne 'resolved') { throw "Missing owner $name." }
    $request=@{operation='deployment-view';id=$name;path=$target.root} | ConvertTo-Json -Compress
    $view=$request | & $shell -NoProfile -NonInteractive -File $backend -RuntimeRoot $RuntimeRoot |
        ConvertFrom-Json -Depth 64 -AsHashtable
    if ($LASTEXITCODE -or $view.status -cne 'deployment-view') { throw "Setup failed for $name. $($view.message)" }
    $cli=& $shell -NoProfile -NonInteractive -File "$RuntimeRoot/vaw.ps1" deployment status -RepositoryPath $target.root |
        ConvertFrom-Json -Depth 64 -AsHashtable
    if ($LASTEXITCODE -or $view.scope -cne $name -or $view.localBinding.ownerId -cne $name -or
        $view.localBinding.state -cne 'bound' -or $cli.localBinding.state -cne 'bound' -or
        $cli.localBinding.ownerId -cne $name -or $cli.held -isnot [bool] -or $view.held -isnot [bool] -or
        $cli.held -ne $view.held -or $view.canMutate -isnot [bool] -or $view.canMutate -or
        $cli.canMutate -isnot [bool] -or $cli.canMutate -or
        $view.hostedExecution -cnotin 'held','not_configured','github_cli' -or
        $view.hostedExecution -cne $cli.hostedExecution -or (Compare-Object $view.localBinding.members $cli.localBinding.members -CaseSensitive)) {
        throw "The installed reader and Setup disagree on $name."
    }
    [pscustomobject]@{owner=$name;held=$view.held;canMutate=$view.canMutate;hosted=$view.hostedExecution
        binding=$view.localBinding.state;members=$view.localBinding.members}
}
