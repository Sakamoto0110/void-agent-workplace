$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$script:bindScript = Join-Path $root 'scripts/bind-workplace.ps1'

$script:assertions = 0
function Assert-True([bool]$Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw $Message }
}
function Write-Json($Value, [string]$Path) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
}
function Read-Json([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json }
function Invoke-Bind([string[]]$Arguments, [int]$ExitCode) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $script:bindScript @Arguments)
    $code = $LASTEXITCODE
    # A preview prints PowerShell's "What if" lines before the JSON.
    $start = [Array]::FindIndex([string[]]$output, [Predicate[string]] { param($line) $line.StartsWith('{') })
    Assert-True ($start -ge 0) "No JSON from bind-workplace.ps1: $($output -join ' ')"
    $result = ($output[$start..($output.Count - 1)] -join "`n") | ConvertFrom-Json
    Assert-True ($code -eq $ExitCode) "Expected exit $ExitCode, got $code`: $($output -join ' ')"
    return $result
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$fixture = [IO.Path]::GetFullPath((Join-Path $temp ('VAW-bind-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $fixture.StartsWith($temp + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe fixture.' }
New-Item -ItemType Directory -Path $fixture | Out-Null

try {
    $platformVersion = [string](Read-Json (Join-Path $root 'version.json')).version
    $profiles = Join-Path $fixture 'profiles'
    $workplaces = Join-Path $fixture 'workplaces'
    $folder = Join-Path $fixture 'folder'
    $bindings = Join-Path $fixture 'registry\bindings.json'
    New-Item -ItemType Directory -Path $profiles, (Join-Path $workplaces 'trio'), $folder, (Split-Path -Parent $bindings) | Out-Null

    foreach ($id in @('alpha', 'beta', 'gamma')) {
        $profileRoot = Join-Path $profiles $id
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample') -Destination $profileRoot -Recurse
        $profile = Read-Json (Join-Path $profileRoot 'profile.json')
        $profile.id = $id
        $profile.acceptedRemoteIdentities = @("remote:example.test/acme/$id")
        Write-Json $profile (Join-Path $profileRoot 'profile.json')
        foreach ($name in @('composition.json', 'adapter-registry.json')) {
            $document = Read-Json (Join-Path $profileRoot $name)
            $document.profileId = $id
            Write-Json $document (Join-Path $profileRoot $name)
        }
        $repository = Join-Path $folder $id
        New-Item -ItemType Directory -Path $repository | Out-Null
        & git -C $repository init --quiet --initial-branch=main
        & git -C $repository remote add origin "git@example.test:acme/$id.git"
        if ($LASTEXITCODE -ne 0) { throw 'Fixture repository failed.' }
        [IO.File]::WriteAllText((Join-Path $repository 'PROJECT.md'), "Fixture authority for $id")
    }
    $revision = [string](Read-Json (Join-Path $profiles 'alpha/profile.json')).revision
    Write-Json ([pscustomobject]@{
        schemaVersion = 1; id = 'trio'; revision = '1'; displayName = 'Synthetic trio'
        platformVersion = $platformVersion; profileRevision = $revision
        members = @('alpha', 'beta', 'gamma' | ForEach-Object { [pscustomobject]@{ profileId = $_; remoteName = 'origin' } })
    }) (Join-Path $workplaces 'trio/workplace.json')

    $packageRoot = Join-Path $fixture 'packages'
    $base = @(
        '-WorkplacePath', $folder, '-WorkplaceId', 'trio', '-WorkplaceRevision', '1',
        '-BindingsPath', $bindings, '-ProfilesPath', $profiles, '-WorkplacesPath', $workplaces
    )
    $bind = $base + @('-Adapter', 'codex,claude', '-DestinationTemplate', "$packageRoot\{profile}\{agent}")

    # A preview writes nothing.
    $preview = Invoke-Bind ($bind + '-WhatIf') 0
    Assert-True ($preview.status -ceq 'would_bind' -and $preview.registration -ceq 'would_register') 'The preview status is wrong.'
    Assert-True (@($preview.packages | Where-Object { $_.status -ceq 'would_install' }).Count -eq 6) 'The preview must plan one package per member and agent.'
    Assert-True (-not (Test-Path -LiteralPath $bindings) -and -not (Test-Path -LiteralPath $packageRoot)) 'The preview wrote something.'

    # One run registers every member and installs every package.
    $bound = Invoke-Bind $bind 0
    Assert-True ($bound.status -ceq 'bound' -and $bound.registration -ceq 'registered' -and $bound.resolution -ceq 'workplace_bound') "Binding failed: $($bound | ConvertTo-Json -Depth 6 -Compress)"
    Assert-True (@($bound.packages | Where-Object { $_.status -ceq 'installed' }).Count -eq 6) 'Every package must be installed.'
    Assert-True (@((Read-Json $bindings).bindings).Count -eq 3) 'Every member must get its project binding.'
    $manifest = Read-Json (Join-Path $packageRoot 'beta\codex\void-package.json')
    Assert-True ($manifest.profileId -ceq 'beta' -and $manifest.workplace.id -ceq 'trio') 'A package must pin its member and workplace.'

    # Running again changes nothing.
    $again = Invoke-Bind $bind 0
    Assert-True ($again.status -ceq 'bound' -and $again.registration -ceq 'already_bound') 'A second run must find the binding.'
    Assert-True (@($again.packages | Where-Object { $_.status -ceq 'already_installed' }).Count -eq 6) 'A second run must keep matching packages.'

    # A different package is replaced only on request.
    $manifestPath = Join-Path $packageRoot 'alpha\claude\void-package.json'
    $changed = Read-Json $manifestPath
    $changed.platformVersion = '0.0.0.1'
    Write-Json $changed $manifestPath
    $refused = Invoke-Bind $bind 1
    Assert-True ($refused.status -ceq 'error' -and $refused.message -like '*Pass -Replace*') 'A different package must not be replaced silently.'
    $replaced = Invoke-Bind ($bind + '-Replace') 0
    Assert-True ($replaced.status -ceq 'bound' -and @($replaced.packages | Where-Object { $_.status -ceq 'replaced' }).Count -eq 1) 'Only the different package must be replaced.'
    Assert-True ((Read-Json $manifestPath).platformVersion -ceq $platformVersion) 'The replaced package must carry this platform version.'

    # Destinations that collide are refused before anything is installed.
    $shared = Join-Path $fixture 'shared'
    $collision = Invoke-Bind ($base + @('-Adapter', 'codex', '-DestinationTemplate', $shared)) 1
    Assert-True ($collision.message -like '*more than one package*' -and -not (Test-Path -LiteralPath $shared)) 'A shared destination must be refused before any install.'

    # A repository outside the definition blocks the whole folder, and nothing is installed.
    $stray = Join-Path $folder 'stray'
    New-Item -ItemType Directory -Path $stray | Out-Null
    & git -C $stray init --quiet
    $other = Join-Path $fixture 'other-packages'
    $blocked = Invoke-Bind ($base + @('-Adapter', 'codex', '-DestinationTemplate', "$other\{profile}")) 9
    Assert-True ($blocked.status -ceq 'workplace_misaligned' -and -not (Test-Path -LiteralPath $other)) 'A misaligned folder must install nothing.'
    Remove-Item -LiteralPath $stray -Recurse -Force

    # A conflicting project binding needs the owner's -Force, which this script never passes.
    $registry = Read-Json $bindings
    ($registry.bindings | Where-Object { $_.profileId -ceq 'gamma' }).profileRevision = '99'
    Write-Json $registry $bindings
    $conflict = Invoke-Bind $bind 1
    Assert-True ($conflict.status -ceq 'error' -and $conflict.message -like '*-Force*') 'A conflicting binding must stop for the owner.'
    Assert-True (((Read-Json $bindings).bindings | Where-Object { $_.profileId -ceq 'gamma' }).profileRevision -ceq '99') 'The conflicting binding must be left as it was.'

    Write-Output "PASS: $script:assertions bind workplace assertions"
}
finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
