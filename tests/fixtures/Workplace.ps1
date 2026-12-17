function Write-Json($Value, [string]$Path) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
}
function Read-Json([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json }

function New-MemberProfile([string]$Id, [string]$Revision = '1') {
    $profileRoot = Join-Path $profiles $Id
    Copy-Item -LiteralPath $sampleProfile -Destination $profileRoot -Recurse
    $profile = Read-Json (Join-Path $profileRoot 'profile.json')
    $profile.id = $Id
    $profile.displayName = "Synthetic $Id"
    $profile.acceptedRemoteIdentities = @("remote:example.test/acme/$Id")
    Write-Json $profile (Join-Path $profileRoot 'profile.json')
    foreach ($name in @('composition.json', 'adapter-registry.json')) {
        $document = Read-Json (Join-Path $profileRoot $name)
        $document.profileId = $Id
        Write-Json $document (Join-Path $profileRoot $name)
    }
    Set-ProfileRevision $Id $Revision
}
function Set-ProfileRevision([string]$Id, [string]$Revision) {
    $profileRoot = Join-Path $profiles $Id
    $profile = Read-Json (Join-Path $profileRoot 'profile.json')
    $profile.revision = $Revision
    Write-Json $profile (Join-Path $profileRoot 'profile.json')
    foreach ($name in @('composition.json', 'adapter-registry.json')) {
        $document = Read-Json (Join-Path $profileRoot $name)
        $document.profileRevision = $Revision
        Write-Json $document (Join-Path $profileRoot $name)
    }
}
function New-Workplace([string]$Id, [string[]]$ProfileIds, [string]$Revision = '1', [string]$Version = $platformVersion, [string]$ProfileRevision = '1') {
    $workplaceRoot = Join-Path $workplaces $Id
    if (-not (Test-Path -LiteralPath $workplaceRoot)) { New-Item -ItemType Directory -Path $workplaceRoot | Out-Null }
    Write-Json ([pscustomobject]@{
        schemaVersion = 1
        id = $Id
        revision = $Revision
        displayName = "Synthetic $Id"
        platformVersion = $Version
        profileRevision = $ProfileRevision
        members = @($ProfileIds | ForEach-Object { [pscustomobject]@{ profileId = $_; remoteName = 'origin' } })
    }) (Join-Path $workplaceRoot 'workplace.json')
}
function New-MemberRepository([string]$Folder, [string]$Name, [string]$ProfileId = $Name) {
    $path = Join-Path $Folder $Name
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    # Git for Windows resolves the absolute parent of a new HEAD when
    # locking it. A lab token deliberately cannot enumerate that parent.
    $meta = Join-Path $path '.git'
    if ([IO.Path]::Exists($meta)) { throw 'Expected a new fixture repository.' }
    [void][IO.Directory]::CreateDirectory($meta)
    [IO.File]::WriteAllText((Join-Path $meta 'HEAD'), 'ref: refs/heads/main' + [char]10)
    & git -C $path init --template= | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Fixture init failed.' }
    & git -C $path remote add origin "git@example.test:acme/$ProfileId.git"
    if ($LASTEXITCODE -ne 0) { throw 'Fixture remote failed.' }
    [IO.File]::WriteAllText((Join-Path $path 'PROJECT.md'), "Fixture authority for $ProfileId")
    return $path
}
function Use-Registry([string]$Name) {
    $directory = Join-Path $fixture "registry-$Name"
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    return Join-Path $directory 'bindings.json'
}
