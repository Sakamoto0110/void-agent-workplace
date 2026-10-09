param([string]$InputPath, [string]$ContextPath, [string]$OutputPath)
$context = Get-Content -Raw -LiteralPath $ContextPath | ConvertFrom-Json
$text = if ($context.invalidResult) { $context.invalidResult } else { '[]' }
[IO.File]::WriteAllText($OutputPath, $text)
