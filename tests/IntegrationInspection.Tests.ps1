$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$launcher = Join-Path $source 'vaw.ps1'
$profile = Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample/profile.json'
$profiles = Split-Path -Parent (Split-Path -Parent $profile)
$pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
$script:assertions = 0

function Assert-True([bool]$Value, [string]$Message) {
    $script:assertions++
    if (-not $Value) { throw $Message }
}
function Inspect([string]$Entry, [int]$ExpectedExit, [string[]]$Arguments) {
    $output = @(& $pwsh -NoProfile -NonInteractive -File $Entry check @Arguments)
    Assert-True ($LASTEXITCODE -eq $ExpectedExit) "Unexpected inspection exit from '$Entry': $($output -join ' ')"
    $output -join [Environment]::NewLine | ConvertFrom-Json -AsHashtable
}
function Write-Json([string]$Path, $Value) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
}
function Fingerprint([string]$Path) {
    (Get-ChildItem -LiteralPath $Path -Force -Recurse -File | Sort-Object FullName | ForEach-Object {
        "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName).Hash)"
    }) -join [Environment]::NewLine
}
function New-Repository([string]$Path) {
    [IO.Directory]::CreateDirectory($Path) | Out-Null
    & git -C $Path init --quiet
    if ($LASTEXITCODE -ne 0) { throw "Git init failed at '$Path'." }
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixture = [IO.Path]::GetFullPath((Join-Path $temp ('VAW-inspect-tests-' + [guid]::NewGuid().ToString('N'))))
if (-not $fixture.StartsWith($temp.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Unsafe inspection fixture path.'
}
[IO.Directory]::CreateDirectory($fixture) | Out-Null
try {
    $workspace = Join-Path $fixture 'workspace'
    $repository = Join-Path $workspace 'Sample'
    $workplaces = Join-Path $fixture 'workplaces'
    $definition = Join-Path $workplaces 'sample-workplace'
    $bindings = Join-Path $fixture 'registry/bindings.json'
    $version = (Get-Content -LiteralPath (Join-Path $source 'version.json') -Raw | ConvertFrom-Json).version
    [IO.Directory]::CreateDirectory($definition) | Out-Null
    [IO.Directory]::CreateDirectory((Split-Path -Parent $bindings)) | Out-Null
    New-Repository $repository
    New-Repository (Join-Path $workspace '.governance')
    Write-Json (Join-Path $definition 'workplace.json') @{
        schemaVersion = 1; id = 'sample-workplace'; revision = '1'; displayName = 'Sample workspace'
        platformVersion = $version; profileRevision = '1'
        members = @(@{ profileId = 'sample'; remoteName = 'origin' })
    }
    Set-Content -LiteralPath (Join-Path $repository 'PROJECT.md') -Value '# Sample'
    $projectArguments = @('-RepositoryPath', $repository, '-BindingsPath', $bindings, '-ProfilesPath', $profiles)
    $workspaceArguments = @('-WorkspacePath', $workspace, '-BindingsPath', $bindings, '-ProfilesPath', $profiles, '-WorkplacesPath', $workplaces)
    $missingRemote = Inspect $launcher 4 $projectArguments
    Assert-True ($missingRemote.checks.binding.status -ceq 'remote_required') 'An absent remote is inactive.'
    & git -C $repository remote add origin 'git@example.test:acme/sample.git'
    if ($LASTEXITCODE -ne 0) { throw 'The fixture remote could not be registered.' }
    $unbound = Inspect $launcher 4 $projectArguments
    Assert-True ($unbound.checks.binding.status -ceq 'binding_required' -and -not (Test-Path -LiteralPath $bindings)) 'Inspection must leave an unbound project unbound.'
    $unboundWorkspace = Inspect $launcher 4 $workspaceArguments
    Assert-True ($unboundWorkspace.checks.binding.status -ceq 'workplace_binding_required') 'An unbound workspace is inactive.'

    Import-Module (Join-Path $source 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force
    Import-Module (Join-Path $source 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
    $registerArgs = @{
        WorkplacePath = $workspace; WorkplaceId = 'sample-workplace'; WorkplaceRevision = '1'
        BindingsPath = $bindings; ProfilesPath = $profiles; WorkplacesPath = $workplaces
    }
    $registration = Register-VoidAgentWorkplaceBinding @registerArgs
    Assert-True ($registration.status -ceq 'registered') 'Fixture registration failed.'
    $before = Fingerprint $fixture
    $bound = Inspect $launcher 0 $projectArguments
    $boundWorkspace = Inspect $launcher 0 $workspaceArguments
    Assert-True ($bound.checks.binding.status -ceq 'bound' -and $boundWorkspace.checks.binding.status -ceq 'workplace_bound') 'Existing project and workspace bindings must resolve.'
    Push-Location -LiteralPath $repository
    try {
        $relative = & $launcher check -RepositoryPath '.' -BindingsPath $bindings -ProfilesPath $profiles | ConvertFrom-Json -AsHashtable
        Assert-True ($LASTEXITCODE -eq 0 -and $relative.target -ceq $repository) 'Relative paths must follow the PowerShell location.'
    } finally { Pop-Location }
    Assert-True ($bound.checks.packages.state -ceq 'inactive' -and $bound.checks.skills.state -ceq 'not_checked') 'Binding alone must not imply installation.'
    $baselineCapability = $bound.capabilities | Where-Object capability -CEQ 'baseline-management/1'
    Assert-True ($baselineCapability.selection -ceq 'inactive') 'An undeclared capability must be inactive.'
    $campaigns = $bound.capabilities | Where-Object capability -CEQ 'campaigns/1'
    Assert-True ($campaigns.selection -ceq 'active' -and $campaigns.health -ceq 'not_checked') 'A declared capability without a probe must remain unchecked.'
    Assert-True ((Fingerprint $fixture) -ceq $before) 'Source inspection wrote fixture data.'

    $package = Join-Path $fixture 'deployment/sample/codex'
    $installArgs = @{
        ProfilePath = $profile; Adapter = 'codex'; DestinationRoot = $package
        BindingsPath = $bindings; WorkplaceId = 'sample-workplace'; WorkplacesPath = $workplaces
    }
    Install-VoidAgentProfileAdapter @installArgs | Out-Null
    $installed = Join-Path $package 'project-binding/vaw.ps1'
    $installedReport = Inspect $installed 0 @('-RepositoryPath', $repository)
    Assert-True ($installedReport.context.registry -ceq $bindings -and $installedReport.checks.packages.state -ceq 'present' -and
        $installedReport.checks.skills.catalogs[0].complete) 'The installed entrypoint must use the pinned registry and read its own catalog.'

    $files = [ordered]@{}
    foreach ($item in (Get-ChildItem -LiteralPath $package -Recurse -Force -File)) {
        $files[$item.FullName] = (Get-FileHash -LiteralPath $item.FullName).Hash.ToLowerInvariant()
    }
    $inventory = Join-Path $fixture 'inventory.json'
    Write-Json $inventory ([ordered]@{ roots = @($package); files = $files })
    Write-Json (Join-Path $fixture 'version.json') @{ version = $version }
    $activation = Join-Path $fixture 'activation.json'
    $receipt = @{
        infrastructureRoot = $fixture; workplacePath = $workspace; bindingsPath = $bindings; platformVersion = $version
        profileRevision = '1'; workplaceRevision = '1'; artifactEdition = 'inspection-test'; packages = @($package)
        packageInventoryPath = $inventory; packageInventorySha256 = (Get-FileHash -LiteralPath $inventory).Hash.ToLowerInvariant()
    }
    Write-Json $activation $receipt
    $selectedArguments = @('-WorkspacePath', $workspace, '-ActivationPath', $activation)
    $before = Fingerprint $fixture
    $selected = Inspect $launcher 0 $selectedArguments
    Assert-True ($selected.context.mode -ceq 'selected' -and $selected.checks.packages.status -ceq 'inventory_verified' -and
        $selected.checks.baseline.state -ceq 'inactive') 'The selected scope must verify package bytes and report an unconfigured baseline.'
    Assert-True ($selected.checks.skills.catalogs.Count -eq 1 -and $selected.checks.skills.catalogs[0].complete) 'Selected package catalog was not inspected.'
    Assert-True ((Fingerprint $fixture) -ceq $before) 'Selected inspection wrote fixture data.'

    [IO.Directory]::CreateDirectory((Join-Path $fixture '.local')) | Out-Null
    $window = Join-Path $fixture '.local/maintenance-window.json'
    Write-Json $window @{ status = 'paused' }
    $paused = Inspect $launcher 13 $selectedArguments
    Assert-True ($paused.checks.binding.state -ceq 'not_checked') 'A paused selection must leave binding unchecked.'
    Write-Json $window @{ status = 'completed' }

    Add-Content -LiteralPath (Join-Path $package 'project-binding/scripts/resolve-workplace-binding.ps1') -Value '# Changed since inventory.'
    $changed = Inspect $launcher 11 $selectedArguments
    Assert-True ($changed.checks.packages.status -ceq 'inventory_invalid' -and $changed.checks.binding.state -ceq 'not_checked') 'A changed package cannot be executed.'
    New-Repository (Join-Path $workspace 'extra')
    $misaligned = Inspect $launcher 11 $workspaceArguments
    Assert-True (@($misaligned.checks.binding.detail.findings | Where-Object code -CEQ 'unexpected_repository').Count -eq 1) 'Native binding findings must be retained.'
    Write-Output "PASS: $script:assertions integration inspection assertions"
} finally {
    if (Test-Path -LiteralPath $fixture -PathType Container) {
        $resolved = (Resolve-Path -LiteralPath $fixture).Path
        if ($resolved -ne $fixture) { throw 'The inspection fixture changed location.' }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
