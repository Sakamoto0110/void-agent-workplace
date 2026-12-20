# Run with a framework-dependent Vaw.Setup.dll. No Claude process or account is needed.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$catalog = $asm.GetType('Vaw.Setup.ClaudeEnvironmentCatalog', $true)
$flags = [Reflection.BindingFlags]'NonPublic,Static'
$find = $catalog.GetMethod('Find', $flags)
$verify = $catalog.GetMethod('Verify', $flags)
$local = $env:LOCALAPPDATA
$roaming = $env:APPDATA
$base = [IO.Directory]::CreateTempSubdirectory('vaw-environment-').FullName
$root = "$base\Test Workspace"
$projects = [string[]]@('Editor','Engine','Inspector','Library' | ForEach-Object { "$root\$_" })
$id = [guid]::NewGuid().ToString()

function Save-TestCatalog([object[]]$Entries, [string]$File = $primary) {
    $record = @{ byAccount = @{ 'opaque-test-account' = @{ presets = $Entries } } }
    [IO.File]::WriteAllText($File, ($record | ConvertTo-Json -Compress -Depth 12))
}
function Find-TestEnvironment {
    $find.Invoke($null, @($root, $projects))
}
function Assert-Refused([scriptblock]$Action, [string]$Case) {
    try { [void](& $Action) }
    catch {
        $errorDetail = $_.Exception.GetBaseException()
        if ($errorDetail -isnot [InvalidOperationException] -or
            $errorDetail.Message.Contains('opaque-test-account') -or $errorDetail.Message.Contains($base)) { throw }
        return
    }
    throw "Accepted an invalid environment ($Case)."
}

try {
    $env:LOCALAPPDATA = "$base\Local"
    $env:APPDATA = "$base\Roaming"
    $profileOne = "$env:LOCALAPPDATA\Claude-Data\claude_test"
    $profileTwo = "$env:APPDATA\Claude"
    $primary = "$profileOne\ccd-session-presets.json"
    $secondary = "$profileTwo\ccd-session-presets.json"
    foreach ($path in @($profileOne, $profileTwo) + $projects) { [void][IO.Directory]::CreateDirectory($path) }
    if ($null -ne (Find-TestEnvironment)) { throw 'An absent catalog was treated as a match.' }
    $partial = @{ id = [guid]::NewGuid().ToString(); name = 'Old root'; target = @{ kind = 'local'; cwd = $root } }
    $stale = @{ id = [guid]::NewGuid().ToString(); name = 'Moved'; target = @{ kind = 'local'; cwd = "$base\Old" } }
    Save-TestCatalog @($partial, $stale)
    if ($null -ne (Find-TestEnvironment)) { throw 'An old or incomplete environment matched.' }
    $partial.name = 'test workspace'
    Save-TestCatalog @($partial)
    Assert-Refused { Find-TestEnvironment } 'conflicting default label'
    $partial.name = 'Old root'
    $target = @{ kind = 'local'; cwd = $root.Replace('\','/') + '/'; additionalFolders = @(
        $projects[2].ToUpperInvariant(), ($projects[0] + '\'), $projects[3].Replace('\','/'), $projects[1]) }
    $entry = @{ id = $id; name = 'My saved workspace'; target = $target
        settings = @{ modelId = 'example'; effort = 'high'; fastMode = $false } }
    Save-TestCatalog @($partial, $entry, $stale)
    $original = [IO.File]::ReadAllText($primary)
    $saved = Find-TestEnvironment
    if ($saved.Id -cne $id -or $saved.Name -cne $entry.name -or $saved.Root -cne $root -or
        (Compare-Object $projects $saved.Projects)) { throw 'The exact path set was not selected.' }
    $verify.Invoke($null, @($saved))
    if ([IO.File]::ReadAllText($primary) -cne $original) { throw 'Catalog changed during verification.' }
    'PASS Read-only path matching, normalized order, stale paths, incomplete presets and label conflicts'

    $target.additionalFolders = $projects
    $target.worktree = $false
    Save-TestCatalog @($entry)
    $verify.Invoke($null, @($saved))
    foreach ($field in 'branch','worktree','useWorktree') {
        foreach ($source in $target, $entry.settings) {
            $source[$field] = if ($field -eq 'branch') { 'main' } else { $true }
            Save-TestCatalog @($entry)
            Assert-Refused { Find-TestEnvironment } "unsafe $field"
            $source.Remove($field)
        }
    }
    foreach ($changed in @($projects[0..2]), @($projects + "$base\Extra"), @($projects + $projects[0])) {
        $target.additionalFolders = $changed
        Save-TestCatalog @($entry)
        Assert-Refused { $verify.Invoke($null, @($saved)) } 'missing, extra or duplicate project'
    }
    $target.additionalFolders = $projects
    foreach ($field in 'name','id') {
        $before = $entry[$field]
        $entry[$field] = [guid]::NewGuid().ToString()
        Save-TestCatalog @($entry)
        Assert-Refused { $verify.Invoke($null, @($saved)) } "changed $field"
        $entry[$field] = $before
    }
    $entry.id = [guid]::Empty.ToString()
    Save-TestCatalog @($entry)
    Assert-Refused { Find-TestEnvironment } 'empty identifier'
    $entry.id = $id
    'PASS Current branches, disabled worktrees, exact project membership and fresh identity checks'

    Save-TestCatalog @($entry) $secondary
    Save-TestCatalog @($stale)
    $verify.Invoke($null, @($saved))
    $partial.name = $entry.name
    Save-TestCatalog @($partial)
    Assert-Refused { Find-TestEnvironment } 'ambiguous label across profiles'
    $partial.name = 'Old root'
    $partial.id = $entry.id
    Save-TestCatalog @($partial)
    Assert-Refused { Find-TestEnvironment } 'reused identifier'
    $entry.name = 'Second exact match'
    $entry.id = [guid]::NewGuid().ToString()
    Save-TestCatalog @($entry)
    Assert-Refused { Find-TestEnvironment } 'multiple matching presets'
    foreach ($invalid in '{', '{}', '{"byAccount":{},"byAccount":{}}') {
        [IO.File]::WriteAllText($primary, $invalid)
        Assert-Refused { Find-TestEnvironment } 'unreadable second catalog'
    }
    Save-TestCatalog @($stale)
    $link = "$base\Linked workspace"
    [void](New-Item -ItemType Junction -Path $link -Target $root)
    try {
        Assert-Refused { $find.Invoke($null, @($link, $projects)) } 'linked root'
        $aliased = [string[]]@("$link\Editor", $projects[1], $projects[2], $projects[3])
        Assert-Refused { $find.Invoke($null, @($root, $aliased)) } 'linked project ancestor'
    }
    finally { [IO.Directory]::Delete($link) }
    $verify.Invoke($null, @($saved))
    'PASS Roaming fallback, cross-profile ambiguity, damaged catalogs and linked paths'
}
finally {
    $env:LOCALAPPDATA = $local
    $env:APPDATA = $roaming
    $resolved = (Resolve-Path -LiteralPath $base).ProviderPath
    if ($resolved -ine $base -or [IO.Path]::GetDirectoryName($resolved) -ine
        [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($resolved) -notlike 'vaw-environment-*' -or
        ((Get-Item -LiteralPath $resolved).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $resolved -Force -Recurse -Attributes ReparsePoint)) {
        throw 'Unexpected path or link in the environment fixture.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
