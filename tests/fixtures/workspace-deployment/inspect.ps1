param([string]$RequestPath,[string]$ResponsePath)
$ErrorActionPreference = 'Stop'
$request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json -AsHashtable
$selectionPath = Join-Path $env:VAW_DEPLOYMENT_FIXTURE 'workplace/.local/cutover.txt'
$selected = if (Test-Path -LiteralPath $selectionPath) { [IO.File]::ReadAllText($selectionPath) }
$status = if (Test-Path -LiteralPath (Join-Path $env:VAW_DEPLOYMENT_FIXTURE 'adoption-blocked')) { 'blocked' } else { 'passed' }
@{
    schemaVersion=1; status=$status; summary='Fixture product selects the candidate payload.'
    dimensions=$request.workspace.dimensions; inUseSnapshotId=$selected
    artifacts=@(foreach($artifact in $request.baseline.artifacts){@{id=$artifact.id;root=$artifact.root}})
    evidence=@(if($selected){$selectionPath})
} | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResponsePath
