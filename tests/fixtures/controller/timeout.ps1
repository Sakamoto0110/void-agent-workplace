param([string]$InputPath, [string]$ContextPath, [string]$OutputPath)
Start-Sleep -Seconds 30
@{} | ConvertTo-Json | Set-Content -LiteralPath $OutputPath
