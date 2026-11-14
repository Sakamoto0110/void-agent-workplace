param(
    [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'),
    [string]$CheckerScript = (Join-Path $PSScriptRoot '../scripts/checkdocs.ps1')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$base = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\')
$fixture = Join-Path $base ('vaw-scoped-tracking-' + [Guid]::NewGuid().ToString('N'))
$repo = Join-Path $fixture 'local'
$peer = Join-Path $fixture 'peer'
$relative = 'examples/documentation/tracking'
$tracking = Join-Path $repo $relative
[IO.Directory]::CreateDirectory((Split-Path $tracking)) | Out-Null
[IO.Directory]::CreateDirectory($peer) | Out-Null
Copy-Item -LiteralPath (Join-Path $InfrastructureRoot $relative) -Destination $tracking -Recurse
$config = Get-Content -LiteralPath (Join-Path $tracking 'checkdocs.json') -Raw | ConvertFrom-Json -AsHashtable
$config.scopeId = 'local'
$config.scopes = @(@{id='peer'; path='../peer'; optional=$false})
$count = 0
function Save([string]$path, [string]$value) { [IO.File]::WriteAllText($path, $value) }
function Check([int]$expected, [string]$diagnostic = '', [bool]$only = $false) {
    Save (Join-Path $repo 'config.json') ($config | ConvertTo-Json -Depth 20)
    $paths = @(Get-ChildItem -LiteralPath $fixture -File -Recurse -Force | Sort-Object FullName)
    $before = @($paths | Get-FileHash | Select-Object -ExpandProperty Hash)
    $parameters = @{RepositoryPath=$repo; ConfigPath=(Join-Path $repo 'config.json'); IncludeUntracked=$true; TrackingOnly=$only}
    $result = & (Join-Path $PSHOME 'pwsh') -NoProfile -NonInteractive -File $CheckerScript @parameters 2>&1
    if ($LASTEXITCODE -ne $expected -or ($diagnostic -and ($result -join "`n") -notlike "*$diagnostic*")) { throw "Expected $expected / $diagnostic; actual: $result" }
    $afterPaths = @(Get-ChildItem -LiteralPath $fixture -File -Recurse -Force | Sort-Object FullName)
    $after = @($afterPaths | Get-FileHash | Select-Object -ExpandProperty Hash)
    if (($paths.FullName -join '|') -cne ($afterPaths.FullName -join '|') -or ($before -join '|') -cne ($after -join '|')) { throw 'Checker changed fixture bytes or membership.' }
    $script:count++
}
try {
    & git -C $repo init --quiet
    Save (Join-Path $peer 'README.MD') "# Peer`n## Dependency`n"
    Save (Join-Path $peer 'unrelated.md') '[Broken](absent.md)'
    $evidencePath = Join-Path $tracking 'EVIDENCE.md'
    $evidence = [IO.File]::ReadAllText($evidencePath)
    Save $evidencePath ($evidence + "`n[External evidence](../../../../peer/README.MD#dependency)`n")
    Check 0
    # A valid generic peer link cannot transfer local planning ownership.
    Copy-Item -LiteralPath (Join-Path $tracking 'ROADMAP.md') -Destination (Join-Path $peer 'ROADMAP.md')
    $todoPath = Join-Path $tracking 'TODO.md'
    $todo = [IO.File]::ReadAllText($todoPath)
    Save $todoPath ($todo.Replace('(ROADMAP.md#a1)', '(../../../../peer/ROADMAP.md#a1)'))
    Check 1 'Parent has an unsafe target'
    Save $todoPath $todo
    Save $evidencePath ($evidence + "`n[External evidence](../../../../peer/README.MD#absent)`n")
    Check 1 'missing anchor'
    Save $evidencePath ($evidence + "`n~~~markdown`n[Example](../../../../peer/missing.md)`n~~~~~`n")
    Check 0
    $config.exclude = @("$relative/TODO.md")
    Check 1 'selected tracking document conflicts with exclude'
    $config.Remove('exclude')
    Save (Join-Path $repo 'unrelated.md') '[Broken](absent.md)'
    Check 0 '' $true
    Check 1 'missing link'
    $roadmap = Join-Path $tracking 'ROADMAP.md'
    Save $roadmap ([IO.File]::ReadAllText($roadmap).Replace('**Child report:** REPORT-A1-1', '**Child report:** none'))
    Check 1 'completed child group needs' $true
    Write-Output "PASS: $count scoped/tracking composition assertions; all invocations read-only"
} finally {
    if ((Split-Path $fixture -Parent) -ne $base -or (Split-Path $fixture -Leaf) -notlike 'vaw-scoped-tracking-*') { throw 'Unsafe fixture cleanup.' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
