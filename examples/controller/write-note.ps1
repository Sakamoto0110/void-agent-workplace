param([string]$InputPath, [string]$ContextPath, [string]$OutputPath)
$ErrorActionPreference = 'Stop'
$inputValue = Get-Content -Raw -LiteralPath $InputPath | ConvertFrom-Json -DateKind String
$context = Get-Content -Raw -LiteralPath $ContextPath | ConvertFrom-Json -DateKind String
if (Test-Path -LiteralPath $context.notePath) { throw 'The demonstration note already exists.' }
# The host selects the destination. The model supplies only text, never a path or command.
[IO.File]::WriteAllText($context.notePath, $inputValue.note, [Text.UTF8Encoding]::new($false))
@{ notePath = $context.notePath; sha256 = (Get-FileHash -LiteralPath $context.notePath).Hash.ToLowerInvariant() } |
    ConvertTo-Json | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
