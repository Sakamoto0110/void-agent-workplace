# Called only by the synthetic workspace transition fixture. No WPF or packaged installation needed.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RuntimeRoot,
    [Parameter(Mandatory)][string]$WorkspacePath,
    [Parameter(Mandatory)][string]$Id
)
$ErrorActionPreference = 'Stop'
$fixture = Get-Item -LiteralPath (Split-Path -Parent $RuntimeRoot) -Force
if ($fixture.Name -cnotmatch '^VAW-adapters-[a-f0-9]{32}$' -or
    $fixture.Parent.FullName -ine [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
    $RuntimeRoot -ine (Join-Path $fixture.FullName 'vaw') -or $WorkspacePath -ine (Join-Path $fixture.FullName 'workspace')) {
    throw 'Run this smoke test through tests/WorkspaceAdapters.Tests.ps1.'
}
$backend = Join-Path $PSScriptRoot '../Vaw.Setup/Support/setup-backend.ps1'
function Invoke-WorkspaceReview([bool]$Apply) {
    $message = @{operation='update'; path=$WorkspacePath; id=$Id; apply=$Apply}
    if ($Apply) { $message.additions=@(); $message.token='A' * 64 }
    $json = $message | ConvertTo-Json -Compress
    $output = $json | & pwsh -NoProfile -NonInteractive -File $backend -RuntimeRoot $RuntimeRoot
    if ($LASTEXITCODE) { throw "Setup failed during the workspace adapter check. $output" }
    ($output -join "`n") | ConvertFrom-Json -AsHashtable
}
$review = Invoke-WorkspaceReview $false
if ($review.status -cne 'review' -or $review.workspaceCheck -cne 'update_available' -or
    $review.canApply -or $review.token -or $review.fromVersion -cne $review.toVersion -or
    $review.checkCommand -notlike "*update -Id '$Id' -AdaptersOnly -Check") {
    throw "Missing read-only same-version workspace review. $($review.reason)"
}
$refusal = Invoke-WorkspaceReview $true
if ($refusal.status -cne 'blocked' -or $refusal.reason -notlike '*exact plan*') {
    throw 'Setup accepted a generic workspace Apply request or reported the wrong refusal.'
}
Write-Output 'PASS Workspace adapter review calls the scoped check and refuses generic Apply.'
