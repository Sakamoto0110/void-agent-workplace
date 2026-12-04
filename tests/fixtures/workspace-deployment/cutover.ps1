param([string]$Phase,[string]$RequestPath,[string]$ResultPath)
$ErrorActionPreference = 'Stop'
$request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json -AsHashtable
$selection = Join-Path $env:VAW_DEPLOYMENT_FIXTURE 'workplace/.local/cutover.txt'
if ($Phase -eq 'cutover') {
    [IO.File]::WriteAllText($selection,$request.snapshotId)
    $active = Get-Content -LiteralPath $request.activationPath -Raw | ConvertFrom-Json -AsHashtable
    $active.fixtureCutover = $request.id
    $active | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $request.activationPath
    if (Test-Path -LiteralPath (Join-Path $env:VAW_DEPLOYMENT_FIXTURE 'lose-cutover')) { throw 'Lost response after cutover.' }
}
$status = 'not_applied'
if (Test-Path -LiteralPath $selection) {
    if ([IO.File]::ReadAllText($selection) -cne $request.snapshotId) { throw 'Different fixture cutover selected.' }
    Copy-Item -LiteralPath $selection -Destination (Join-Path $request.directory 'effective-cutover.txt')
    $status = 'deployed'
}
@{id=$request.id;snapshotId=$request.snapshotId;status=$status;evidence='effective-cutover.txt'
    activationSha256=(Get-FileHash -LiteralPath $request.activationPath).Hash.ToLowerInvariant()} |
    ConvertTo-Json | Set-Content -LiteralPath $ResultPath
