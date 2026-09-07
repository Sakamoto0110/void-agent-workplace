$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$modulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Binding\VoidAgent.Binding.psm1'
$profilesPath = Join-Path $PSScriptRoot '..\profiles'
Import-Module $modulePath -Force

$script:assertions = 0

function Assert-Equal {
    param(
        [Parameter(Mandatory = $true)]
        $Expected,

        [Parameter(Mandatory = $true)]
        $Actual,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $script:assertions++
    if ($Expected -cne $Actual) {
        throw "$Message Expected '$Expected', got '$Actual'."
    }
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = Join-Path $tempRoot ('VoidAgentWorkplace-tests-' + [Guid]::NewGuid().ToString('N'))
$resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)

if (-not $resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($resolvedTestRoot)).StartsWith('VoidAgentWorkplace-tests-', [StringComparison]::Ordinal)) {
    throw "Refusing to use unsafe test directory '$resolvedTestRoot'."
}

New-Item -ItemType Directory -Path $resolvedTestRoot | Out-Null

try {
    $httpsIdentity = ConvertTo-VoidAgentRemoteIdentity 'https://github.com/Sakamoto0110/NekoLib.git'
    $sshIdentity = ConvertTo-VoidAgentRemoteIdentity 'git@github.com:Sakamoto0110/NekoLib.git'
    $sshUriIdentity = ConvertTo-VoidAgentRemoteIdentity 'ssh://git@github.com/Sakamoto0110/NekoLib.git'

    Assert-Equal 'remote:github.com/Sakamoto0110/NekoLib' $httpsIdentity 'HTTPS normalization failed.'
    Assert-Equal $httpsIdentity $sshIdentity 'SCP-style SSH must match HTTPS.'
    Assert-Equal $httpsIdentity $sshUriIdentity 'SSH URI must match HTTPS.'

    $credentialIdentity = ConvertTo-VoidAgentRemoteIdentity 'https://user:secret@github.com/Sakamoto0110/NekoLib.git?token=ignored#fragment'
    $customPortIdentity = ConvertTo-VoidAgentRemoteIdentity 'ssh://git@example.test:2222/group/repository.git'
    Assert-Equal $httpsIdentity $credentialIdentity 'Credentials and URI metadata must not enter the identity.'
    Assert-Equal 'remote:example.test:2222/group/repository' $customPortIdentity 'A non-default port must remain in the identity.'

    $noRemoteRepository = Join-Path $resolvedTestRoot 'no-remote'
    New-Item -ItemType Directory -Path $noRemoteRepository | Out-Null
    & git -C $noRemoteRepository init --initial-branch=main | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not initialize the no-remote test repository.'
    }

    $missingRemote = Resolve-VoidAgentBinding `
        -RepositoryPath $noRemoteRepository `
        -BindingsPath (Join-Path $resolvedTestRoot 'missing-bindings.json') `
        -ProfilesPath $profilesPath
    Assert-Equal 'remote_required' $missingRemote.status 'A repository without remotes must stop.'

    $repository = Join-Path $resolvedTestRoot 'bound'
    New-Item -ItemType Directory -Path $repository | Out-Null
    & git -C $repository init --initial-branch=main | Out-Null
    & git -C $repository remote add origin 'git@github.com:Sakamoto0110/NekoLib.git'
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not initialize the bound test repository.'
    }

    $nekolibProfile = Get-Content -Raw -LiteralPath (Join-Path $profilesPath 'nekolib\profile.json') | ConvertFrom-Json
    $profilePaths = @($nekolibProfile.compatibility.requiredPaths)
    $profilePaths += @($nekolibProfile.authority.PSObject.Properties | ForEach-Object { [string]$_.Value })
    $profilePaths += @($nekolibProfile.routes | ForEach-Object { @($_.authority) })
    foreach ($relativePath in @($profilePaths | Sort-Object -Unique)) {
        $fullPath = Join-Path $repository $relativePath
        $parent = Split-Path -Parent $fullPath
        if (-not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        if (-not (Test-Path -LiteralPath $fullPath)) {
            New-Item -ItemType File -Path $fullPath | Out-Null
        }
    }

    $bindingsPath = Join-Path $resolvedTestRoot 'config\bindings.json'
    $missingBinding = Resolve-VoidAgentBinding `
        -RepositoryPath $repository `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'binding_required' $missingBinding.status 'An unregistered remote must require a binding.'

    $registered = Register-VoidAgentBinding `
        -RepositoryPath $repository `
        -RemoteName origin `
        -ProfileId nekolib `
        -ProfileRevision 4 `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'registered' $registered.status 'Binding registration failed.'

    $resolved = Resolve-VoidAgentBinding `
        -RepositoryPath $repository `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'bound' $resolved.status 'Registered binding did not resolve.'
    Assert-Equal 'nekolib' $resolved.profileId 'Resolved profile ID is wrong.'
    Assert-Equal '4' $resolved.profileRevision 'Resolved profile revision is wrong.'

    $alreadyBound = Register-VoidAgentBinding `
        -RepositoryPath $repository `
        -RemoteName origin `
        -ProfileId nekolib `
        -ProfileRevision 4 `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'already_bound' $alreadyBound.status 'Idempotent registration failed.'

    Remove-Item -LiteralPath (Join-Path $repository 'NekoLib.sln')
    $incompatible = Resolve-VoidAgentBinding `
        -RepositoryPath $repository `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'profile_incompatible' $incompatible.status 'Missing required project paths must suspend the profile.'
    New-Item -ItemType File -Path (Join-Path $repository 'NekoLib.sln') | Out-Null

    $config = Get-Content -Raw -LiteralPath $bindingsPath | ConvertFrom-Json
    $config.bindings[0].profileRevision = '999'
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($bindingsPath, ($config | ConvertTo-Json -Depth 10), $utf8NoBom)
    $revisionMismatch = Resolve-VoidAgentBinding `
        -RepositoryPath $repository `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'profile_revision_mismatch' $revisionMismatch.status 'A changed profile revision must not be adopted silently.'

    Write-Output "PASS: $script:assertions binding assertions"
}
finally {
    if (Test-Path -LiteralPath $resolvedTestRoot) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
