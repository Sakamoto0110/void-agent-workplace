#requires -Version 7.5
[CmdletBinding()]
param([Parameter(Mandatory)][string]$DestinationDirectory)
$ErrorActionPreference = 'Stop'
$destination = [IO.Path]::GetFullPath($DestinationDirectory)
if (Test-Path -LiteralPath $destination) { throw 'Choose a new demonstration directory.' }
New-Item -ItemType Directory -Path $destination | Out-Null
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'write-note.ps1') -Destination $destination
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'authority.txt') -Destination $destination
$authorityPath = Join-Path $destination 'authority.txt'
$policy = @{
    schemaVersion = 1; controllerId = 'synthetic_demo'; agentId = 'synthetic'
    limits = @{maxRequests = 20; maxCorrections = 3; maxSeconds = 600; maxOperationSeconds = 10; maxResourceChars = 4096}
    resources = @(@{
        id = 'authority'; path = $authorityPath; requires = @()
        sha256 = (Get-FileHash -LiteralPath $authorityPath).Hash.ToLowerInvariant()
    })
    operations = @(@{
        id = 'write_note'; description = 'Write one note to the host-selected demonstration path after reading the authority.'
        handlerPath = 'write-note.ps1'; requires = @('authority')
        inputSchema = @{
            type = 'object'; properties = @{note = @{type = 'string'; minLength = 1; maxLength = 1000}}
            required = @('note'); additionalProperties = $false
        }
    })
    completionOperation = 'write_note'; context = @{notePath = (Join-Path $destination 'note.txt')}
}
$policyPath = Join-Path $destination 'policy.json'
$policy | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $policyPath -Encoding utf8NoBOM
@{policyPath = $policyPath; evidenceDirectory = (Join-Path $destination 'evidence')} | ConvertTo-Json
