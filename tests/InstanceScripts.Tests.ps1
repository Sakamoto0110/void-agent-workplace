#Requires -Version 7.3
# Run tools/databases/Build.ps1 first.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$tools = [IO.Path]::GetFullPath("$PSScriptRoot/../tools/databases")
$base = [IO.Directory]::CreateTempSubdirectory('vaw-db-test-').FullName
$runtime = Join-Path $base 'runtime'
$params = @{RuntimeRoot=$runtime; InstallationId='global'}
function Denied([scriptblock]$Test) {
    try { & $Test } catch { return }
    throw 'Unexpected success.'
}
try {
    [void][IO.Directory]::CreateDirectory($runtime)
    [IO.File]::WriteAllText("$runtime/version.json",'{"productId":"void-agent-workplace","version":"0.17.0.0"}')
    [IO.File]::WriteAllText("$runtime/vaw.ps1",'')
    git -C $runtime init -q
    if ($LASTEXITCODE) { throw 'Git initialization failed.' }
    Denied { & "$tools/New-Instance.ps1" @params }
    if (Test-Path "$runtime/databases") { throw 'Created an unprotected instance.' }
    & "$tools/Protect-Instance.ps1" @params
    if ((& "$tools/New-Instance.ps1" @params).result -ne 'Created' -or
        (& "$tools/New-Instance.ps1" @params).result -ne 'Already exists') { throw 'Unexpected creation result.' }
    $reader = [IO.File]::Open("$runtime/mcp/bridge.lock",'Open','Read','Read')
    try {
        Denied { & "$tools/Update-Instance.ps1" @params }
        if (Test-Path "$runtime/installations/bridge.pause") { throw 'A busy writer was paused.' }
    } finally { $reader.Dispose() }
    $copy = Join-Path $base 'backup'
    $null = & "$tools/Backup-Instance.ps1" @params -Backup $copy
    $null = & "$tools/Update-Instance.ps1" @params
    $null = & "$tools/Repair-Instance.ps1" @params
    Denied { & "$tools/Reset-Instance.ps1" @params }
    $plan = & "$tools/Reset-Instance.ps1" @params -Preview
    $null = & "$tools/Reset-Instance.ps1" @params -Confirmation $plan.result.confirmation
    Denied { & "$tools/Restore-Instance.ps1" @params -Backup $copy }
    $plan = & "$tools/Restore-Instance.ps1" @params -Backup $copy -Preview
    $null = & "$tools/Restore-Instance.ps1" @params -Backup $copy -Confirmation $plan.result.confirmation
    $null = & "$tools/Test-Instance.ps1" @params
    Denied { & "$tools/Recover-Instance.ps1" @params }
    Denied { & "$tools/Remove-Instance.ps1" @params }
    $plan = & "$tools/Remove-Instance.ps1" @params -Preview
    $null = & "$tools/Remove-Instance.ps1" @params -Confirmation $plan.result.confirmation
    if ((Test-Path "$runtime/databases") -or (Test-Path "$runtime/installations/bridge.pause")) {
        throw 'Unexpected instance or pending pause.'
    }
    $null = & "$tools/Restore-Instance.ps1" @params -Backup $copy
    if ((git -C $runtime ls-files --others --exclude-standard -- databases '.vaw-data-*')) {
        throw 'Generated stores or journals visible to Git.'
    }
    'PASS private provisioning, cold reader protection, recovery and explicit destructive lifecycle'
} finally {
    $root = Get-Item -LiteralPath $base -Force
    if ($root.Parent.FullName -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        $root.Name -like 'vaw-db-test-*' -and !$root.LinkTarget) { [IO.Directory]::Delete($root.FullName,$true) }
}
