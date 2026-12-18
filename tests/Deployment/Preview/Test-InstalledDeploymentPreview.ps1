# Opt-in smoke test for a configured owner and the signed-in GitHub CLI.
# Use the trusted Setup or Program Files PowerShell. No grant or worker is invoked.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RepositoryPath)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$entry=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../../vaw.ps1'))
$root=[IO.Path]::GetFullPath($RepositoryPath)
$shell=[Environment]::ProcessPath
$policy='.governance/state/deployment-config/policy.json'
$request='.governance/state/deployment-config/request.json'
$status=& $shell -NoProfile -NonInteractive -File $entry deployment status -RepositoryPath $root
if ($LASTEXITCODE) { throw "Cannot read deployment status. $status" }
$report=$status | ConvertFrom-Json -AsHashtable
if ($report.held -or $report.localBinding.state -cne 'bound' -or $report.hostedExecution -cne 'github_cli' -or
    $report.reconciliationRequired -or $report.agentPrerequisites.missingFiles.Count) {
    throw 'Select a configured owner with no outstanding reconciliation.'
}
# The executable repeats registration in a clean child process. A normal shell
# can find Git while the child fails to resolve the same workspace.
$result=& $shell -NoProfile -NonInteractive -File $entry deployment prepare -RepositoryPath $root -PolicyPath $policy -RequestPath $request
if ($LASTEXITCODE) { throw "Installed agent could not prepare the bound installation. $result" }
$preview=$result | ConvertFrom-Json -AsHashtable -Depth 90
if ($preview.status -cne 'review_required' -or $preview.canMutate -isnot [bool] -or $preview.canMutate -or
    $preview.plan.scope -cne $report.localBinding.ownerId -or $preview.plan.operation -cne 'run' -or
    $preview.planSha256 -cnotmatch '^[0-9a-f]{64}$' -or
    $preview.plan.requestSha256 -ine (Get-FileHash -LiteralPath (Join-Path $root $request)).Hash -or
    $preview.plan.policySha256 -ine (Get-FileHash -LiteralPath (Join-Path $root $policy)).Hash -or
    (Compare-Object $report.localBinding.members $preview.policy.membership -CaseSensitive)) {
    throw 'The installed preview disagrees with the local registration or reviewed inputs.'
}
"PASS $($preview.plan.scope) with $($preview.policy.membership.Count) registered members. Review only."
