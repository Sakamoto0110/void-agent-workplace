# Exercise private workspace links and registry copies without loading a live installation.
[CmdletBinding()]
param([string]$RuntimeRoot = (Join-Path $PSScriptRoot '../..'))
$ErrorActionPreference = 'Stop'
$base = [IO.Directory]::CreateTempSubdirectory('vaw-workspace-links-').FullName
$source = Join-Path $base 'source'
$previousLocal = $env:LOCALAPPDATA
try {
    $env:LOCALAPPDATA = Join-Path $base 'local-data'
    foreach ($name in 'Activation','Registration','Filesystem','Binding') {
        $relative = "src/VoidAgent.$name"
        $destination = [IO.Directory]::CreateDirectory((Join-Path $source $relative)).FullName
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $RuntimeRoot $relative) -File -Filter '*.ps*1') {
            Copy-Item -LiteralPath $file.FullName -Destination $destination
        }
    }
    $module = Import-Module (Join-Path $source 'src/VoidAgent.Activation/VoidAgent.Activation.psm1') -PassThru
    & $module {
        param($Fixture, $Runtime)

        function New-TestLink([string]$Path, [string]$Destination) {
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
            $kind = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
            [void](New-Item -ItemType $kind -Path $Path -Target $Destination)
        }
        function Assert-Refused([scriptblock]$Operation, [string]$Case, [string]$Reason) {
            try { $null = & $Operation } catch {
                if (!$_.Exception.Message.Contains($Reason)) { throw }
                return
            }
            throw "Accepted an unsafe operation: $Case"
        }
        function New-TestRegistry([string]$Directory, [string]$Revision) {
            $folder = [IO.Directory]::CreateDirectory((Join-Path $Runtime "registry/$Directory")).FullName
            $bindings = Join-Path $folder 'bindings.json'
            $pin = @{remoteName='origin'; remoteIdentity='remote:example.invalid/demo/member'
                profileId='member'; profileRevision=$Revision}
            $row = @{workplaceId='demo'; workplaceRevision=$Revision; members=@($pin)}
            @{schemaVersion=1; bindings=@($pin)} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $bindings
            @{schemaVersion=1; workplaceBindings=@($row)} | ConvertTo-Json -Depth 5 |
                Set-Content -LiteralPath (Join-Path $folder 'workplace-bindings.json')
            return $bindings
        }

        $primary = New-TestRegistry 'primary' '24'
        $secondary = New-TestRegistry 'old mirror' '22'
        $companion = Join-Path (Split-Path -Parent $secondary) 'workplace-bindings.json'
        $record = @{workplaceId='demo'; workplaceRevision='24'; bindingsPath=$primary; registryMirrors=@($secondary)}
        $paths = @($primary, $secondary)
        $hashes = Get-ChildItem -LiteralPath (Join-Path $Runtime 'registry') -Recurse -File | Get-FileHash
        $root = Join-Path $Fixture 'Demo workspace'
        $child = Join-Path $root 'Member'
        $governance = [IO.Directory]::CreateDirectory((Join-Path $root '.governance')).FullName
        $index = @{activations=@{demo=@{type='workspace'}}}
        $protected = Join-Path $governance 'protected.txt'
        [IO.File]::WriteAllText($protected, 'fixture')
        $handle = [IO.File]::Open($protected, 'Open', 'Read', 'None')
        try {
            Assert-Refused { Assert-LifecyclePurgeTarget $index 'demo' $governance } 'unreadable governance' 'Choose Uninstall'
            $index.activations.demo.deletionId = 'pending'
            Assert-Refused { Assert-LifecyclePurgeTarget $index 'demo' $governance } 'unreadable retry' 'Permanent uninstall blocked'
        } finally { $handle.Dispose() }
        if (!(Assert-LifecyclePurgeTarget $index 'demo' $governance) -or
            [IO.File]::ReadAllText($protected) -cne 'fixture') { throw 'Failed to verify the unlocked fixture.' }
        'PASS Inaccessible governance blocks permanent removal and preserves the original file'
        $members = @(@{id='member'; root=$child; registered=$true})
        $packages = @(foreach ($agent in 'codex','claude') {
            $path = [IO.Directory]::CreateDirectory((Join-Path $Runtime "installations/packages/$agent")).FullName
            [IO.File]::WriteAllText((Join-Path $path 'keep.txt'), $agent)
            @{path=$path; agent=$agent; bindingsPath=$primary; workplace=@{id='demo'; revision='24'}}
        })
        $selected = Select-LifecycleRegistries $record $packages $paths
        if ($selected.paths.Count -ne 1 -or $selected.paths[0] -cne $primary -or
            $selected.preserved.Count -ne 2 -or !($selected.preserved -join "`n").Contains($secondary) -or
            !($selected.preserved -join "`n").Contains($companion)) {
            throw 'Expected only the current primary to be targeted and the older mirror to be reported as preserved.'
        }
        $record.bindingsPath = $secondary
        $record.registryMirrors = @($primary)
        Assert-Refused { Select-LifecycleRegistries $record $packages $paths } 'wrong primary revision' 'different workplace revision'
        $record.bindingsPath = $primary
        $record.registryMirrors = @($secondary)
        $packages[1].bindingsPath = $secondary
        Assert-Refused { Select-LifecycleRegistries $record $packages $paths } 'wrong package registry revision' 'different workplace revision'
        $packages[1].bindingsPath = $primary
        foreach ($hash in $hashes) {
            if ((Get-FileHash -LiteralPath $hash.Path).Hash -cne $hash.Hash) { throw 'Review modified a registry.' }
        }
        'PASS Current registry selected, older secondary preserved and mismatched primary or package source refused'

        $codex = Join-Path $root '.agents/skills'
        $claude = Join-Path $child '.claude/skills'
        $foreign = Join-Path $root '.claude/skills'
        $physical = [IO.Directory]::CreateDirectory((Join-Path $child '.agents/skills')).FullName
        $outside = Join-Path $root 'Unregistered/.agents/skills'
        $otherTarget = [IO.Directory]::CreateDirectory((Join-Path $Runtime 'installations/packages/claude-old')).FullName
        [IO.File]::WriteAllText((Join-Path $physical 'keep.txt'), 'physical')
        New-TestLink $codex $packages[0].path
        New-TestLink $claude $packages[1].path
        New-TestLink $foreign $otherTarget
        New-TestLink $outside $packages[0].path
        $links = @(Get-LifecycleExposureLinks $root $members $packages)
        if ($links.Count -ne 2 -or (Compare-Object @($codex,$claude) $links.path)) { throw 'Wrong exposure selection.' }
        $rootLink = $links | Where-Object path -EQ $codex
        $childLink = $links | Where-Object path -EQ $claude
        if ($rootLink.target -ne $packages[0].path -or $childLink.target -ne $packages[1].path -or
            $rootLink.kind -ne (Get-Item -LiteralPath $codex).LinkType -or
            $childLink.kind -ne (Get-Item -LiteralPath $claude).LinkType) { throw 'Incomplete link identity.' }
        $forged = @{path=$outside; target=$rootLink.target; kind=$rootLink.kind}
        Assert-Refused { Remove-LifecycleExposureLink $forged $root $members $packages } 'unregistered member' 'Managed skill link changed'
        foreach ($replacement in $otherTarget, $packages[0].path) {
            [IO.Directory]::Delete($claude, $false)
            New-TestLink $claude $replacement
            Assert-Refused { Remove-LifecycleExposureLink $childLink $root $members $packages } 'retargeted link' 'Managed skill link changed'
            if ((Get-Item -LiteralPath $claude).Target -ne $replacement) { throw 'The replacement link was changed.' }
        }
        [IO.Directory]::Delete($claude, $false)
        New-TestLink $claude $packages[1].path
        foreach ($link in $links) {
            Remove-LifecycleExposureLink $link $root $members $packages
            if (Get-Item -LiteralPath $link.path -Force -ErrorAction SilentlyContinue) { throw 'A reviewed link remains.' }
        }
        foreach ($package in $packages) {
            if ([IO.File]::ReadAllText((Join-Path $package.path 'keep.txt')) -cne $package.agent) { throw 'Package target changed.' }
        }
        if ((Get-Item -LiteralPath $outside).Target -ne $packages[0].path -or
            (Get-Item -LiteralPath $foreign).Target -ne $otherTarget -or
            [IO.File]::ReadAllText((Join-Path $physical 'keep.txt')) -cne 'physical') { throw 'Unrelated exposure changed.' }
        'PASS Only reviewed workspace and member links removed, drift rejected and all target directories preserved'
    } $base $source
} finally {
    $env:LOCALAPPDATA = $previousLocal
    if ((Resolve-Path -LiteralPath $base).ProviderPath -ne $base -or
        [IO.Path]::GetDirectoryName($base) -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($base) -notlike 'vaw-workspace-links-*') { throw 'Unexpected fixture path.' }
    Remove-Item -LiteralPath $base -Recurse -Force
}
