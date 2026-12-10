param([string]$WorkspaceActivator, [string]$WorkspaceQualifier)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ([bool]$WorkspaceActivator -ne [bool]$WorkspaceQualifier) {
    throw 'Test the workspace activation entrypoint with both the activator and its qualification step.'
}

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
    $governanceDirectory = Join-Path $folder '.governance'
    New-Item -ItemType Directory -Path $governanceDirectory | Out-Null
    & git -C $governanceDirectory init --quiet
    if ($LASTEXITCODE -ne 0) { throw 'The fixture governance repository could not be initialized.' }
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
    $beta = $bound.packages | Where-Object { $_.profileId -ceq 'beta' -and $_.agent -ceq 'codex' }
    $runtime = Read-Json (Join-Path $beta.commandRoot 'runtime.json')
    $contract = [IO.File]::ReadAllText($beta.activationContractPath)
    Assert-True ($runtime.bindingsPath -ceq $bindings -and $runtime.commandRoot -ceq $beta.commandRoot -and
        $contract.Contains($beta.commandRoot) -and $contract.Contains($bindings)) 'The workplace package must record its absolute activation paths.'
    $installedResolver = Join-Path $beta.commandRoot 'scripts/resolve-workplace-binding.ps1'
    $installedResolution = (& pwsh -NoProfile -NonInteractive -File $installedResolver -WorkplacePath $folder) | ConvertFrom-Json
    Assert-True ($LASTEXITCODE -eq 0 -and $installedResolution.status -ceq 'workplace_bound') 'Workplace resolution must use the installed registry pin.'

    # Running again changes nothing.
    $again = Invoke-Bind $bind 0
    Assert-True ($again.status -ceq 'bound' -and $again.registration -ceq 'already_bound') 'A second run must find the binding.'
    Assert-True (@($again.packages | Where-Object { $_.status -ceq 'already_installed' }).Count -eq 6) 'A second run must keep matching packages.'

    # Prepare a replacement generation with a separate validation registry.
    $candidateRoot = Join-Path $fixture 'candidate'
    New-Item -ItemType Directory -Path $candidateRoot | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $candidateRoot 'registry') | Out-Null
    $rehearsal = Join-Path $candidateRoot 'registry/products'
    Copy-Item -LiteralPath (Split-Path -Parent $bindings) -Destination $rehearsal -Recurse
    $rehearsalRegistry = Join-Path $rehearsal 'bindings.json'
    $vawEntry = Join-Path $root 'vaw.ps1'
    if ($WorkspaceActivator) {
        $governance = Join-Path $fixture 'governance'
        New-Item -ItemType Directory -Path (Join-Path $governance '.local') | Out-Null
        $entry = Join-Path $governance 'Activate.ps1'
        Copy-Item -LiteralPath $WorkspaceActivator -Destination $entry
        $selection = Join-Path $governance '.local/activation.json'
    } else {
        $selection = Join-Path $fixture 'activation.json'
    }
    Write-Json @{ platformVersion = $platformVersion; workplacePath = $folder; bindingsPath = $bindings; packages = @($bound.packages.destination) } $selection
    $beforeSelection = (Get-FileHash -LiteralPath $selection).Hash
    $beforeBindings = (Get-FileHash -LiteralPath $bindings).Hash
    $beforeContract = (Get-FileHash -LiteralPath $beta.activationContractPath).Hash
    if ($WorkspaceActivator) {
        $layout = (& pwsh -NoProfile -NonInteractive -File $entry -InfrastructureRoot $root `
            -Type Workspace -Root $folder -ResolveOnly) | ConvertFrom-Json
        Assert-True ($LASTEXITCODE -eq 0 -and $layout.status -ceq 'resolved' -and
            $layout.governancePath -ceq $governanceDirectory -and $layout.members.Count -eq 3) 'The workspace activator must resolve the shared governance layout.'
        $qualificationEntry = Join-Path $governance 'Qualify.ps1'
        Copy-Item -LiteralPath $WorkspaceQualifier -Destination $qualificationEntry
        Copy-Item -LiteralPath $profiles, $workplaces -Destination $candidateRoot -Recurse
        $evidence = Join-Path $candidateRoot 'evidence'
        New-Item -ItemType Directory -Path $evidence | Out-Null
        Set-Content -LiteralPath (Join-Path $evidence 'source-path.txt') -Value $root
        $stagedRecipe = @'
$ErrorActionPreference = 'Stop'
$stage = Split-Path -Parent $PSScriptRoot
$prepared = Get-Content -LiteralPath (Join-Path $stage 'prepared-update.json') -Raw | ConvertFrom-Json -AsHashtable
if ($prepared.nativeChecks.Count -ne 6 -or $prepared.selection.bindingsPath -ceq $prepared.qualificationBindingsPath) {
    throw 'The existing qualification recipe requires all packages to be prepared against the active registry pin.'
}
$inventoryPath = Join-Path $stage 'package-inventory.json'
$inventory = Get-Content -LiteralPath $inventoryPath -Raw | ConvertFrom-Json -AsHashtable
$inventory | ConvertTo-Json -Depth 12 -Compress | Set-Content -LiteralPath $inventoryPath
$sourceCommit = 'synthetic-source'
$qualification = @{ status = 'passed'; sourceCommit = $sourceCommit; productPackages = $inventory.roots.Count }
$qualificationPath = Join-Path $stage 'package-qualification.json'
$qualification | ConvertTo-Json | Set-Content -LiteralPath $qualificationPath
$activation = $prepared.selection
$activation.sourceCommit = $sourceCommit
$activation.packageInventoryPath = $inventoryPath
$activation.packageInventorySha256 = (Get-FileHash -LiteralPath $inventoryPath).Hash.ToLowerInvariant()
$activation.qualificationPath = $qualificationPath
$activation.qualificationSha256 = (Get-FileHash -LiteralPath $qualificationPath).Hash.ToLowerInvariant()
$activation | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $stage 'activation.json')
'@
        Set-Content -LiteralPath (Join-Path $evidence 'qualify.ps1') -Value $stagedRecipe
        $qualified = (& pwsh -NoProfile -NonInteractive -File $entry -DestinationRoot $candidateRoot) | ConvertFrom-Json
        Assert-True ($LASTEXITCODE -eq 0 -and $qualified.status -ceq 'qualified' -and $qualified.packageCount -eq 6) 'The activation entrypoint must run preparation and the existing qualification recipe in one call.'
        $prepared = Read-Json $qualified.preparationReceiptPath
        $cutover = Read-Json $qualified.candidateActivationPath
        Assert-True ($cutover.bindingsPath -ceq $bindings -and (Read-Json $qualified.qualificationPath).status -ceq 'passed' -and
            $cutover.packageInventoryPath -cne $prepared.selection.packageInventoryPath) 'The cutover files must keep the active registry and the distinct qualified inventory.'
    } else {
        $prepared = (& pwsh -NoProfile -NonInteractive -File $vawEntry installation prepare-update `
            -ActivationPath $selection -BindingsPath $rehearsalRegistry -DestinationRoot $candidateRoot) | ConvertFrom-Json
    }
    Assert-True ($LASTEXITCODE -eq 0 -and $prepared.status -ceq 'prepared') "Update preparation failed: $($prepared | ConvertTo-Json -Compress)"
    Assert-True ($prepared.selection.packages.Count -eq 6 -and $prepared.selection.bindingsPath -ceq $bindings -and
        $prepared.qualificationBindingsPath -ceq $rehearsalRegistry) 'The candidate must keep the active registry separate from the rehearsal registry.'
    Assert-True ((Read-Json $prepared.receiptPath).status -ceq 'prepared') 'The proposed selection was not persisted.'
    if ($WorkspaceActivator) {
        $receipt = Read-Json $prepared.receiptPath
        Assert-True (@($receipt.nativeChecks | Where-Object { $_.workplace -ceq 'workplace_bound' -and $_.skills -gt 0 }).Count -eq 6) 'The workspace activator must prepare and verify every package in one invocation.'
        $legacy = (& pwsh -NoProfile -NonInteractive -File $entry -InfrastructureRoot $root -WorkplacePath $folder -BindingsPath $bindings) | ConvertFrom-Json
        Assert-True ($LASTEXITCODE -eq 14 -and $legacy.status -ceq 'qualified_activation_required') 'The legacy invocation must still refuse to replace a modern selection.'
    }
    $candidateInventory = Read-Json $prepared.selection.packageInventoryPath
    Assert-True ($prepared.selection.packageInventorySha256 -ceq (Get-FileHash -LiteralPath $prepared.selection.packageInventoryPath).Hash.ToLowerInvariant() -and
        (@($candidateInventory.roots) -join ',') -ceq (@($prepared.selection.packages) -join ',')) 'The receipt must name the new inventory and its hash.'
    foreach ($item in $prepared.packages) {
        $newRuntime = Read-Json (Join-Path $item.commandRoot 'runtime.json')
        $newContract = [IO.File]::ReadAllText($item.activationContractPath)
        $newSkill = [IO.File]::ReadAllText((Join-Path $item.commandRoot 'SKILL.md'))
        Assert-True ($newRuntime.bindingsPath -ceq $bindings -and $newRuntime.commandRoot -ceq $item.commandRoot -and
            $newContract.Contains($item.commandRoot) -and $newContract.Contains($bindings) -and
            $newSkill.Contains($item.activationContractPath) -and -not $newContract.Contains($packageRoot)) 'The replacement package retained an old path or used the rehearsal registry.'
        $oldMember = $folder | Join-Path -ChildPath $newRuntime.profileId
        $catalog = (& pwsh -NoProfile -NonInteractive -File (Join-Path $item.commandRoot 'vaw.ps1') skills list `
            -RepositoryPath $oldMember -Json) | ConvertFrom-Json
        Assert-True ($LASTEXITCODE -eq 0 -and $catalog.complete) 'The replacement package could not discover skills with the active registry pin.'
    }
    Assert-True ((Get-FileHash -LiteralPath $selection).Hash -ceq $beforeSelection -and
        (Get-FileHash -LiteralPath $bindings).Hash -ceq $beforeBindings -and
        (Get-FileHash -LiteralPath $beta.activationContractPath).Hash -ceq $beforeContract) 'Preparation changed the current activation, registry, or package.'
    $refusedDest = (& pwsh -NoProfile -NonInteractive -File $vawEntry installation prepare-update `
        -ActivationPath $selection -BindingsPath $rehearsalRegistry -DestinationRoot (Join-Path $beta.destination 'nested')) | ConvertFrom-Json
    Assert-True ($LASTEXITCODE -eq 1 -and $refusedDest.message -like '*inside a selected package*') 'Preparation must refuse to write inside a selected package.'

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
