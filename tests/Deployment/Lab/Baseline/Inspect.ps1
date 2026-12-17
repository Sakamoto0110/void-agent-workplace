param([string]$RequestPath,[string]$ResponsePath)
$ErrorActionPreference='Stop'
$req=Get-Content -Raw -LiteralPath $RequestPath|ConvertFrom-Json -AsHashtable
$file=Join-Path $req.workspace.outputRoots[0] 'effective.json'
$slot=Get-Content -Raw -LiteralPath $file|ConvertFrom-Json -AsHashtable
$actual=@(foreach ($item in $slot.artifacts) {
    $path=Join-Path $item.root $item.name
    if ((Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant() -cne $item.sha256) { throw 'Changed artifact' }
    @{id=$item.id;root=$item.root}
})
@{schemaVersion=1;status='passed';summary='Checked selected release bytes and resolved output slots.'
    artifacts=$actual;dimensions=$req.workspace.dimensions;evidence=@($file);inUseSnapshotId=$null
} | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResponsePath
