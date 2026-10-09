param([string]$InputPath, [string]$ContextPath, [string]$OutputPath)
$ErrorActionPreference = 'Stop'
$context = Get-Content -Raw -LiteralPath $ContextPath | ConvertFrom-Json
[IO.File]::WriteAllText($context.markerPath, 'Effect before failure.')
throw 'Failure after a partial effect.'
