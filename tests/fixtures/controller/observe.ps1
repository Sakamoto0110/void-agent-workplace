param([string]$InputPath, [string]$ContextPath, [string]$OutputPath)
$ErrorActionPreference = 'Stop'
$context = Get-Content -Raw -LiteralPath $ContextPath | ConvertFrom-Json -DateKind String
$inputValue = Get-Content -Raw -LiteralPath $InputPath | ConvertFrom-Json -DateKind String
Copy-Item -LiteralPath $ContextPath -Destination ($context.markerPath + '.context.json')
[IO.File]::AppendAllText($context.markerPath, $inputValue.reason + [Environment]::NewLine)
@{observed = $inputValue.reason} | ConvertTo-Json | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
