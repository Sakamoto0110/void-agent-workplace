$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Read-only installation status: synthetic fixtures only. Nothing here touches the real selection, registries or projects.
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$statusScript = Join-Path $repoRoot 'scripts\installation.ps1'
$launcher = Join-Path $repoRoot 'vaw.ps1'
$adapterModulePath = Join-Path $repoRoot 'src\VoidAgent.Adapters\VoidAgent.Adapters.psm1'
$profilePath = Join-Path $PSScriptRoot 'fixtures\synthetic-profile\profiles\sample\profile.json'
$pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
$briefBudgetBytes = 1200

$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = Join-Path $tempRoot ('VoidAgentWorkplace-status-tests-' + [Guid]::NewGuid().ToString('N'))
$resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
if (-not $resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($resolvedTestRoot)).StartsWith('VoidAgentWorkplace-status-tests-', [StringComparison]::Ordinal)) {
    throw "Refusing to use unsafe test directory '$resolvedTestRoot'."
}
New-Item -ItemType Directory -Path $resolvedTestRoot | Out-Null
# Any default-location write by a tool under test lands in the sandbox, never in the real profile.
$savedEnv = @{ LOCALAPPDATA = $env:LOCALAPPDATA; APPDATA = $env:APPDATA }
$env:LOCALAPPDATA = Join-Path $resolvedTestRoot 'sandbox-local'; $env:APPDATA = Join-Path $resolvedTestRoot 'sandbox-roaming'
New-Item -ItemType Directory -Path $env:LOCALAPPDATA, $env:APPDATA | Out-Null

function Invoke-Script([string]$File, [string[]]$Arguments) {
    $out = @(& $pwsh -NoProfile -NonInteractive -File $File @Arguments 2>&1)
    [pscustomobject]@{ Exit = $LASTEXITCODE; Text = ($out -join "`n") }
}
function Get-TreeFingerprint([string]$Path) {
    (Get-ChildItem -LiteralPath $Path -Recurse -Force -File | Sort-Object FullName | ForEach-Object { '{0}|{1}|{2}' -f $_.FullName.Substring($Path.Length), $_.Length, $_.LastWriteTimeUtc.Ticks }) -join "`n"
}
function New-Fixture([string]$Name) {
    $root = Join-Path $resolvedTestRoot $Name
    $dirs = @('.local', 'gov', 'deploy\packages\a\codex', 'deploy\packages\b\claude', 'bindings', 'mirror')
    foreach ($d in $dirs) { New-Item -ItemType Directory -Path (Join-Path $root $d) -Force | Out-Null }
    Set-Content -LiteralPath (Join-Path $root 'version.json') -Value '{"version":"1.2.3.4"}'
    Set-Content -LiteralPath (Join-Path $root 'deploy\packages\a\codex\file.txt') -Value 'a'
    Set-Content -LiteralPath (Join-Path $root 'deploy\packages\b\claude\file.txt') -Value 'b'
    $inventory = Join-Path $root 'deploy\package-inventory.json'
    Set-Content -LiteralPath $inventory -Value '{"roots":[]}'
    $m1 = Join-Path $root 'bindings\pixie.json'; $m2 = Join-Path $root 'mirror\bindings.json'
    Set-Content -LiteralPath $m1 -Value '{"bindings":[]}'; Set-Content -LiteralPath $m2 -Value '{"bindings":[]}'
    $policy = Join-Path $root 'policy.json'; Set-Content -LiteralPath $policy -Value '{}'
    $activation = [ordered]@{
        infrastructureRoot = $root; platformVersion = '1.2.3.4'; profileRevision = 10; workplaceRevision = 12
        bindingsPath = $m1; registryMirrors = @($m1, $m2)
        packages = @((Join-Path $root 'deploy\packages\a\codex'), (Join-Path $root 'deploy\packages\b\claude'))
        packageInventoryPath = $inventory; packageInventorySha256 = (Get-FileHash -LiteralPath $inventory -Algorithm SHA256).Hash.ToLowerInvariant()
        artifactEdition = 'gen-test'; sourceCommit = 'abcdef0123456789abcdef0123456789abcdef01'
        baseline = [ordered]@{ PolicyPath = $policy; nested = [ordered]@{ locations = $policy } }
    }
    $activationFile = Join-Path $root 'gov\activation.json'
    $activation | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $activationFile
    Set-Content -LiteralPath (Join-Path $root '.local\installation.json') -Value '{"schemaVersion":1,"activationPath":"gov/activation.json"}'
    [pscustomobject]@{ Root = $root; Activation = $activationFile; M2 = $m2; Policy = $policy; Inventory = $inventory; Packages = $activation.packages }
}
function Get-Status($Fixture, [string[]]$Extra = @()) {
    $r = Invoke-Script $statusScript (@('-Action', 'status', '-InfrastructureRoot', $Fixture.Root) + $Extra)
    $parsed = $null
    try { $parsed = $r.Text | ConvertFrom-Json -AsHashtable } catch { throw "Status output is not JSON: $($r.Text)" }
    [pscustomobject]@{ Exit = $r.Exit; Text = $r.Text; Json = $parsed }
}
function Has-Issue($Json, [string]$Code) { @($Json.issues | Where-Object { $_.code -ceq $Code }).Count -eq 1 }

try {
    # 1. healthy installation: short, deterministic, valid, read-only
    $f = New-Fixture 'ok'
    $before = Get-TreeFingerprint $resolvedTestRoot
    $a = Get-Status $f; $b = Get-Status $f
    Assert-Equal $before (Get-TreeFingerprint $resolvedTestRoot) 'Status changed files.'
    Assert-Equal 0 $a.Exit 'Healthy status exit.'
    Assert-Equal 'ok' $a.Json.status 'Healthy status value.'
    Assert-Equal $a.Text $b.Text 'Status output is not deterministic.'
    Assert-True ([Text.Encoding]::UTF8.GetByteCount($a.Text) -le $briefBudgetBytes) "Status brief exceeds $briefBudgetBytes bytes."
    Assert-True ($a.Text -notmatch '\d{4}-\d{2}-\d{2}T\d') 'Brief must not contain timestamps.'
    Assert-Equal 'gen-test' $a.Json.generation 'Generation.'
    Assert-Equal 'abcdef0' $a.Json.source 'Source shortened.'
    Assert-Equal 2 $a.Json.packages.count 'Package count.'
    Assert-Equal 0 $a.Json.packages.missing 'Package missing count.'
    Assert-Equal 'ok' $a.Json.packages.inventory 'Inventory state.'
    Assert-Equal 0 $a.Json.references.missing 'References missing.'
    Assert-True ($a.Json.references.total -ge 4) 'References are collected from nested properties.'
    Assert-True $a.Json.registry.identical 'Mirrors identical.'
    Assert-Equal 'none' $a.Json.window 'No window.'
    Assert-Equal 0 @($a.Json.issues).Count 'Healthy status has no issues.'
    Assert-True ($a.Json.etag -cmatch '^[0-9a-f]{16}$') 'Etag format.'

    # 2. conditional response and detail sections
    $same = Get-Status $f @('-IfNotChanged', $a.Json.etag)
    Assert-True $same.Json.unchanged 'Same etag must report unchanged.'
    Assert-True ($same.Text.Length -lt 80) 'Unchanged response must be tiny.'
    $other = Get-Status $f @('-IfNotChanged', '0000000000000000')
    Assert-Equal 'ok' $other.Json.status 'Different etag returns the full brief.'
    $refs = Get-Status $f @('-Detail', 'references')
    Assert-Equal 'references' $refs.Json.section 'Detail section name.'
    Assert-True (@($refs.Json.items).Count -ge 4 -and @($refs.Json.items | Where-Object { -not $_.exists }).Count -eq 0) 'Detail references list.'
    Assert-Equal 2 @((Get-Status $f @('-Detail', 'packages')).Json.items).Count 'Detail packages.'
    Assert-Equal 2 @((Get-Status $f @('-Detail', 'registry')).Json.items).Count 'Detail registry.'
    Assert-Equal 'tree' (Get-Status $f @('-Detail', 'tree')).Json.section 'Detail tree.'

    # 3. corruption is reported with stable codes
    $f = New-Fixture 'pkg'; Remove-Item -LiteralPath $f.Packages[1] -Recurse -Force
    $s = Get-Status $f
    Assert-Equal 11 $s.Exit 'Missing package exit.'; Assert-Equal 'error' $s.Json.status 'Missing package status.'; Assert-True (Has-Issue $s.Json 'package_missing') 'package_missing issue.'
    $f = New-Fixture 'inv'; Set-Content -LiteralPath $f.Inventory -Value '{"roots":["changed"]}'
    $s = Get-Status $f
    Assert-Equal 11 $s.Exit 'Changed inventory exit.'; Assert-True (Has-Issue $s.Json 'inventory_changed') 'inventory_changed issue.'
    $f = New-Fixture 'ref'; Remove-Item -LiteralPath $f.Policy -Force
    $s = Get-Status $f
    Assert-Equal 11 $s.Exit 'Missing reference exit.'; Assert-True (Has-Issue $s.Json 'reference_missing') 'reference_missing issue.'
    Assert-Equal 1 $s.Json.references.missing 'Missing reference counted once (same path, two keys).'
    $f = New-Fixture 'ver'; Set-Content -LiteralPath (Join-Path $f.Root 'version.json') -Value '{"version":"9.9.9.9"}'
    $before = Get-TreeFingerprint $f.Root
    $s = Get-Status $f
    Assert-Equal 11 $s.Exit 'Version mismatch exit.'; Assert-True (Has-Issue $s.Json 'tree_version_differs') 'tree_version_differs issue.'
    Assert-Equal 'error' $s.Json.status 'Version mismatch status.'
    Assert-Equal $false $s.Json.inspectionOnly 'Unsupported version cannot grant inspection.'
    Assert-Equal '9.9.9.9' $s.Json.tree.version 'Host version.'
    Assert-Equal '1.2.3.4' $s.Json.platform 'Selected version.'
    Assert-Equal $before (Get-TreeFingerprint $f.Root) 'Version check changed the selection.'

    # 4. registry mirrors
    $f = New-Fixture 'mir'; Set-Content -LiteralPath $f.M2 -Value '{"bindings":[1]}'
    $s = Get-Status $f
    Assert-Equal 10 $s.Exit 'Diverged mirror exit.'; Assert-Equal 'warning' $s.Json.status 'Diverged mirror status.'; Assert-True (Has-Issue $s.Json 'registry_mirror_diverged') 'registry_mirror_diverged issue.'
    Remove-Item -LiteralPath $f.M2 -Force
    $s = Get-Status $f
    Assert-Equal 11 $s.Exit 'Missing mirror exit.'; Assert-True (Has-Issue $s.Json 'registry_mirror_missing') 'registry_mirror_missing issue.'

    # 5. maintenance window
    foreach ($case in @(@('paused', 13), @('failed', 13), @('completed', 0))) {
        $f = New-Fixture "win-$($case[0])"
        Set-Content -LiteralPath (Join-Path $f.Root '.local\maintenance-window.json') -Value (@{ status = $case[0] } | ConvertTo-Json)
        $s = Get-Status $f
        Assert-Equal $case[1] $s.Exit "Window $($case[0]) exit."
        Assert-Equal $case[0] $s.Json.window "Window $($case[0]) reported."
    }

    # 6. a copy that is not the active root, and an unconfigured context
    $f = New-Fixture 'active'
    $copy = Join-Path $resolvedTestRoot 'copy'
    New-Item -ItemType Directory -Path (Join-Path $copy 'scripts'), (Join-Path $copy '.local') | Out-Null
    Copy-Item -LiteralPath $statusScript -Destination (Join-Path $copy 'scripts\installation.ps1')
    Set-Content -LiteralPath (Join-Path $copy 'version.json') -Value '{"version":"1.2.3.4"}'
    (@{ schemaVersion = 1; activationPath = $f.Activation } | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $copy '.local\installation.json')
    $r = Invoke-Script (Join-Path $copy 'scripts\installation.ps1') @('-Action', 'status'); $j = $r.Text | ConvertFrom-Json -AsHashtable
    Assert-Equal 12 $r.Exit 'Retained copy exit.'; Assert-Equal 'retained' $j.status 'Retained copy status.'; Assert-True ($j.note -match 'not the active root') 'Retained copy note.'
    Assert-Equal $f.Root $j.root 'Retained copy reports the active root.'
    $bare = Join-Path $resolvedTestRoot 'bare'
    New-Item -ItemType Directory -Path (Join-Path $bare 'scripts') | Out-Null
    Copy-Item -LiteralPath $statusScript -Destination (Join-Path $bare 'scripts\installation.ps1')
    Set-Content -LiteralPath (Join-Path $bare 'version.json') -Value '{"version":"1.2.3.4"}'
    # A test temp directory can itself be nested under a configured installation.
    $r = Invoke-Script (Join-Path $bare 'scripts\installation.ps1') @('-Action', 'status', '-InfrastructureRoot', $bare); $j = $r.Text | ConvertFrom-Json -AsHashtable
    Assert-Equal 4 $r.Exit 'Unconfigured exit.'; Assert-Equal 'unconfigured' $j.status 'Unconfigured status.'

    # 7. the launcher routes to it and rejects foreign parameters
    $f = New-Fixture 'launcher'
    $direct = (Get-Status $f).Text
    $viaLauncher = Invoke-Script $launcher @('installation', 'status', '-InfrastructureRoot', $f.Root)
    Assert-Equal 0 $viaLauncher.Exit 'Launcher exit.'; Assert-Equal $direct $viaLauncher.Text 'Launcher output differs from the script.'
    $foreign = Invoke-Script $launcher @('installation', 'status', '-InfrastructureRoot', $f.Root, '-PolicyPath', 'x')
    Assert-Equal 1 $foreign.Exit 'Foreign parameter must be rejected.'; Assert-True ($foreign.Text -match 'does not belong') 'Foreign parameter message.'

    # 8. shipped inside installed packages (the builder copies a fixed script list)
    Import-Module $adapterModulePath -Force
    $pkg = Join-Path $resolvedTestRoot 'package-codex'
    $install = Install-VoidAgentProfileAdapter -ProfilePath $profilePath -Adapter codex -DestinationRoot $pkg
    Assert-Equal 'installed' $install.status 'Package install.'
    $installedScript = Join-Path $pkg 'project-binding\scripts\installation.ps1'
    Assert-True (Test-Path -LiteralPath $installedScript -PathType Leaf) 'installation.ps1 is not shipped in the package.'
    $fromPackage = Invoke-Script (Join-Path $pkg 'project-binding\vaw.ps1') @('installation', 'status', '-InfrastructureRoot', $f.Root)
    Assert-Equal 0 $fromPackage.Exit "Installed launcher failed: $($fromPackage.Text)"; Assert-Equal $direct $fromPackage.Text 'Installed status differs from the source status.'

    # 9. nothing above wrote outside the sandbox it was given (fixtures are never modified by status itself)
    $f = New-Fixture 'final'
    $before = Get-TreeFingerprint $f.Root
    1..3 | ForEach-Object { Get-Status $f | Out-Null; Get-Status $f @('-Detail', 'references') | Out-Null }
    Assert-Equal $before (Get-TreeFingerprint $f.Root) 'Repeated status calls changed the fixture.'

    Write-Output "PASS: $script:assertions installation status assertions"
}
finally {
    foreach ($k in $savedEnv.Keys) { if ($null -eq $savedEnv[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue } else { Set-Item "Env:$k" $savedEnv[$k] } }
    if (Test-Path -LiteralPath $resolvedTestRoot -PathType Container) { Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force }
}
