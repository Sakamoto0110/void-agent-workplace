$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$modulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Binding\VoidAgent.Binding.psm1'
$profilesPath = Join-Path $PSScriptRoot 'fixtures\synthetic-profile\profiles'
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
    $httpsIdentity = ConvertTo-VoidAgentRemoteIdentity 'https://example.test/acme/sample.git'
    $sshIdentity = ConvertTo-VoidAgentRemoteIdentity 'git@example.test:acme/sample.git'
    $sshUriIdentity = ConvertTo-VoidAgentRemoteIdentity 'ssh://git@example.test/acme/sample.git'

    Assert-Equal 'remote:example.test/acme/sample' $httpsIdentity 'HTTPS normalization failed.'
    Assert-Equal $httpsIdentity $sshIdentity 'SCP-style SSH must match HTTPS.'
    Assert-Equal $httpsIdentity $sshUriIdentity 'SSH URI must match HTTPS.'

    $credentialIdentity = ConvertTo-VoidAgentRemoteIdentity 'https://user:secret@example.test/acme/sample.git?token=ignored#fragment'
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
    & git -C $repository remote add origin 'git@example.test:acme/sample.git'
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not initialize the bound test repository.'
    }

    $sampleProfile = Get-Content -Raw -LiteralPath (Join-Path $profilesPath 'sample\profile.json') | ConvertFrom-Json
    $profilePaths = @($sampleProfile.compatibility.requiredPaths)
    $profilePaths += @($sampleProfile.authority.PSObject.Properties | ForEach-Object { [string]$_.Value })
    $profilePaths += @($sampleProfile.routes | ForEach-Object { @($_.authority) })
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
        -ProfileId sample `
        -ProfileRevision 1 `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'registered' $registered.status 'Binding registration failed.'

    $resolved = Resolve-VoidAgentBinding `
        -RepositoryPath $repository `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'bound' $resolved.status 'Registered binding did not resolve.'
    Assert-Equal 'sample' $resolved.profileId 'Resolved profile ID is wrong.'
    Assert-Equal '1' $resolved.profileRevision 'Resolved profile revision is wrong.'

    $alreadyBound = Register-VoidAgentBinding `
        -RepositoryPath $repository `
        -RemoteName origin `
        -ProfileId sample `
        -ProfileRevision 1 `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'already_bound' $alreadyBound.status 'Idempotent registration failed.'

    Remove-Item -LiteralPath (Join-Path $repository 'PROJECT.md')
    $incompatible = Resolve-VoidAgentBinding `
        -RepositoryPath $repository `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'profile_incompatible' $incompatible.status 'Missing required project paths must suspend the profile.'
    New-Item -ItemType File -Path (Join-Path $repository 'PROJECT.md') | Out-Null

    $config = Get-Content -Raw -LiteralPath $bindingsPath | ConvertFrom-Json
    $config.bindings[0].profileRevision = '999'
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($bindingsPath, ($config | ConvertTo-Json -Depth 10), $utf8NoBom)
    $revisionMismatch = Resolve-VoidAgentBinding `
        -RepositoryPath $repository `
        -BindingsPath $bindingsPath `
        -ProfilesPath $profilesPath
    Assert-Equal 'profile_revision_mismatch' $revisionMismatch.status 'A changed profile revision must not be adopted silently.'

    $registration = @{
        RepositoryPath = $repository; RemoteName = 'origin'; ProfileId = 'sample'
        ProfileRevision = '1'; BindingsPath = $bindingsPath; ProfilesPath = $profilesPath; Force = $true
    }
    $originalHash = (Get-FileHash -LiteralPath $bindingsPath).Hash
    $preview = Register-VoidAgentBinding @registration -WhatIf
    Assert-Equal 'would_register' $preview.status 'Replacement preview failed.'
    Assert-Equal $originalHash (Get-FileHash -LiteralPath $bindingsPath).Hash 'Replacement preview changed bindings.'
    $replacement = Register-VoidAgentBinding @registration
    Assert-Equal 'registered' $replacement.status 'Existing binding replacement failed.'
    $updatedConfig = Get-Content -Raw -LiteralPath $bindingsPath | ConvertFrom-Json
    Assert-Equal '1' $updatedConfig.bindings[0].profileRevision 'Binding revision was not replaced.'

    & git -C $repository remote add mirror 'https://example.test/acme/sample.git'
    $registration.RemoteName = 'mirror'
    Register-VoidAgentBinding @registration | Out-Null
    $updatedConfig = Get-Content -Raw -LiteralPath $bindingsPath | ConvertFrom-Json
    Assert-Equal 2 @($updatedConfig.bindings).Count 'Adding a binding discarded an existing entry.'
    Assert-Equal '1' @($updatedConfig.bindings | Where-Object remoteName -eq origin)[0].profileRevision 'Existing binding was changed by addition.'

    $badRegistry = Join-Path $resolvedTestRoot 'invalid-bindings.json'
    [IO.File]::WriteAllBytes($badRegistry, [byte[]](0xEF, 0xBB, 0xBF, 0x7B, 0x22, 0x78, 0x22, 0x3A, 0x22, 0xFF, 0x22, 0x7D))
    $invalidRejected = $false
    try { Resolve-VoidAgentBinding -RepositoryPath $repository -BindingsPath $badRegistry -ProfilesPath $profilesPath | Out-Null }
    catch { $invalidRejected = $_.Exception.Message -like '*not valid strict UTF-8 JSON*' }
    Assert-Equal $true $invalidRejected 'Binding reads must reject invalid UTF-8 after a BOM.'

    Write-Output "PASS: $script:assertions binding assertions"
}
finally {
    if (Test-Path -LiteralPath $resolvedTestRoot) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
