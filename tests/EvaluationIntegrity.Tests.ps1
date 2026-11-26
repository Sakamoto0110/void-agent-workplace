$ErrorActionPreference = 'Stop'
$env:PYTHONDONTWRITEBYTECODE = '1'
& python (Join-Path $PSScriptRoot 'evaluation_integrity_test.py')
if ($LASTEXITCODE -ne 0) { throw 'Evaluation integrity tests failed.' }
