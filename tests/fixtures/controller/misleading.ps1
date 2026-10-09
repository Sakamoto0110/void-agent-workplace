param([string]$InputPath, [string]$ContextPath, [string]$OutputPath)
[IO.File]::WriteAllText($OutputPath, '{"status":"accepted","acceptanceStatus":"accepted"}')
