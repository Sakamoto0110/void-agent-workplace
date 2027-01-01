#Requires -Version 7.3
# Exercise the public scripts with a separately built CLI and synthetic registrations only.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$InstanceCli)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = [IO.Path]::GetFullPath("$PSScriptRoot/..")
$exe = Get-Item -LiteralPath $InstanceCli
if ($exe.Name -cne 'Vaw.Instances.exe') { throw 'Expected the built instance executable.' }
foreach ($name in 'GIT_DIR','GIT_WORK_TREE','GIT_COMMON_DIR','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY') {
    if ([Environment]::GetEnvironmentVariable($name)) { throw "Remove $name before running the isolated test." }
}
$base = [IO.Directory]::CreateTempSubdirectory('vaw-foundation-').FullName
$runtime = "$base/runtime"
$tools = "$runtime/tools/databases"
$team = "$base/team"
$review = "$base/review"
$parameters = @{RuntimeRoot=[IO.Path]::GetFullPath($runtime); InstallationId='team'}
function Write-ExampleJson($Path,$Value) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 9 -Compress))
}
function Invoke-ExampleGit([string]$Root) {
    & git -C $Root -c "core.hooksPath=$base/hooks" -c core.autocrlf=false -c commit.gpgsign=false @args
    if ($LASTEXITCODE) { throw "Fixture git operation failed in $Root." }
}
function Assert-Denied([scriptblock]$Operation) {
    try { $null = & $Operation 2>$null } catch { return }
    throw 'Unexpected success with an invalid selection or stale review.'
}
try {
    foreach ($folder in $tools,"$runtime/scripts","$runtime/registry","$runtime/apps/Vaw.Instances/bin","$base/hooks") {
        [void][IO.Directory]::CreateDirectory($folder)
    }
    Copy-Item -Path "$source/tools/databases/*.ps1" -Destination $tools
    Copy-Item -LiteralPath "$source/scripts/bridge-maintenance.ps1" -Destination "$runtime/scripts"
    $filesystem = [IO.Directory]::CreateDirectory("$runtime/src/VoidAgent.Filesystem")
    Copy-Item -LiteralPath "$source/src/VoidAgent.Filesystem/Storage.ps1" -Destination $filesystem.FullName
    Copy-Item -LiteralPath $exe.Directory.FullName -Destination "$runtime/apps/Vaw.Instances/bin/cli" -Recurse
    Write-ExampleJson "$runtime/version.json" @{productId='void-agent-workplace';version='0.17.0.0'}
    [IO.File]::WriteAllText("$runtime/vaw.ps1",'')
    $catalog = @{schemaVersion=1; activations=@{}}
    $approval = @{installation='team'; scopes=@(); pins=@()}
    $paths = @{}
    foreach ($key in 'roadmap','todo','findings','issues','requirements','validations','changelog','history') {
        $leaf = if ($key -eq 'requirements') { 'VALIDATION_REQUIREMENTS' } else { $key.ToUpperInvariant() }
        $paths[$key] = "docs/$leaf.md"
    }
    foreach ($id in 'team','alpha','beta') {
        $workspace = $id -eq 'team'
        $root = if ($workspace) { $team } else { "$team/$id" }
        $kind = if ($workspace) { 'workspace' } else { 'project' }
        $gov = "$root/.governance"
        $folder = if ($workspace) { $gov } else { $root }
        [void][IO.Directory]::CreateDirectory("$gov/state")
        $state = @{schemaVersion=1; id=$id; type=$kind; infrastructureRoot=$parameters.RuntimeRoot}
        $activation = [IO.Path]::GetFullPath("$gov/state/activation.json")
        $proof = @{id=$id; governanceId=[guid]::NewGuid().ToString('N')}
        $entry = @{governanceId=$proof.governanceId;type=$kind;activationPath=$activation}
        if ($workspace) { $state.workplacePath=[IO.Path]::GetFullPath($root) }
        else {
            $state.projectPath=[IO.Path]::GetFullPath($root)
            $entry.workspaceId='team'
            Write-ExampleJson "$gov/profile.json" @{schemaVersion=1;id=$id;profileId=$id;infrastructureRoot=$parameters.RuntimeRoot}
        }
        Write-ExampleJson $activation $state
        Write-ExampleJson "$gov/state/governance-origin.json" $proof
        $catalog.activations[$id] = $entry

        $options = @{RepositoryPath=$folder;Scope=$kind;IncludeHistory=$true;Paths=$paths;ConfigPath='docs/checkdocs.json'}
        $pack = "$source/scripts/documentation-pack.ps1"
        $rows = & $pack @options -Apply
        if ($workspace) {
            # Make a single linked example live in the workspace. Fenced examples must never count.
            foreach ($row in $rows | Where-Object Tracking -eq 'selected') {
                $file = Join-Path $folder $row.Path
                $match = [regex]::Match([IO.File]::ReadAllText($file),'(?ms)^```markdown\r?\n(.+?)^```\r?$')
                if (!$match.Success) { throw 'Missing worked example.' }
                $record = $match.Groups[1].Value.Replace('**Scope:** workspace','**Scope:** team')
                # Alpha writes the guide and Beta consumes its saved selection.
                # Neither member alone can qualify the exchange.
                if ($row.Kind -eq 'issues') {
                    $record = $record.Replace('**Report:** ', '**Report:** Alpha exported the shortened guide. Beta restored the selection from the prior export. ')
                }
                if ($row.Kind -eq 'validations') {
                    $record = $record.Replace('**Environment:** ', '**Environment:** Alpha exporter and Beta reader. ')
                }
                [IO.File]::AppendAllText($file, "`n" + $record)
            }
        } else {
            [IO.File]::AppendAllText("$folder/docs/FINDINGS.md", @"

<!-- vaw:block id="F-1" -->
## Local display

**Record ID:** F-1
**Scope:** $id
**Date:** 01/05/2026 09:35 +00:00
**Status:** dismissed
**Observation:** The $id label appears twice.
**Evidence:** List and detail both show $id.
**Investigation:** Compare the two views of the same item.
**Outcome:** confirmed-behavior
**Disposition:** Each view needs its own label.
<!-- vaw:end -->
"@)
        }
        if (@(& $pack @options -Apply | Where-Object Action -ne 'preserve').Count) { throw 'Second adoption changed the set.' }
        $check = & pwsh -NoProfile -File "$source/scripts/checkdocs.ps1" -RepositoryPath $folder -ConfigPath "$folder/docs/checkdocs.json" -TrackingOnly
        if ($LASTEXITCODE) { throw "Tracking check failed. $check" }

        [void][IO.Directory]::CreateDirectory("$review/$id/docs")
        $items = @(foreach ($key in 'findings','issues','requirements','validations') {
            @{id=$key;kind='doc';path=$paths[$key]}
        })
        $manifest = "docs/search-scope.json"
        Write-ExampleJson "$folder/$manifest" @{scope=$id;repository=$id;default='exclude';sources=$items}
        Copy-Item -LiteralPath "$folder/$manifest" -Destination "$review/$id/$manifest"
        Invoke-ExampleGit $folder init -q
        [IO.File]::AppendAllLines("$folder/.git/info/exclude",[string[]]@('','/.governance/','/state/'))
        Invoke-ExampleGit $folder add -- README.md docs
        Invoke-ExampleGit $folder -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'Synthetic guide'
        if (Invoke-ExampleGit $folder status --porcelain) { throw 'Unreviewed fixture files.' }
        $hashes = @{}
        foreach ($relative in @($items.path) + $manifest) {
            $hashes[$relative] = (Get-FileHash -LiteralPath "$folder/$relative").Hash
        }
        $approval.scopes += @{
            id=$id;folder=$id;revision=(Invoke-ExampleGit $folder rev-parse HEAD);state='clean'
            statusHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]@()))
            manifestHash=$hashes[$manifest];entries=$items.Count;hashes=$hashes
        }
    }
    Write-ExampleJson "$runtime/registry/activations.json" $catalog
    Write-ExampleJson "$review/review.json" $approval
    & "$tools/Protect-Instance.ps1" @parameters
    $null = & "$tools/New-Instance.ps1" @parameters
    $selection = $parameters + @{Review=$review}
    $find = "$tools/Find-Document.ps1"
    $first = (& "$tools/Update-DocumentIndex.ps1" @selection).result
    $again = (& "$tools/Update-DocumentIndex.ps1" @selection).result
    $rebuilt = (& "$tools/Update-DocumentIndex.ps1" @selection -Full).result
    if ($first.parsed -ne 12 -or $again.parsed -ne 0 -or $rebuilt.parsed -ne 12) { throw 'Unexpected incremental or full refresh.' }
    $list = (& $find @selection -ListBlocks).result
    $locals = @($list.blocks | Where-Object Id -ceq 'F-1')
    $issues = @($list.blocks | Where-Object Path -ceq 'docs/ISSUES.md')
    if ($list.notices.Count -or $list.blocks.Count -ne 6 -or $issues.Count -ne 1 -or $issues[0].scope -cne 'team' -or
        ($locals.scope | Sort-Object) -join ',' -cne 'alpha,beta') { throw "Unexpected projection. $($list | ConvertTo-Json -Depth 4)" }
    $issue = (& $find @selection -Scope team -RecordId $issues[0].id).result
    if ($issue.text -cnotmatch 'Alpha exported.+Beta restored' -or $issue.pointer.scope -cne 'team' -or
        $issue.pointer.length -ne [Text.Encoding]::UTF8.GetByteCount($issue.text)) { throw 'Wrong integration report.' }
    foreach ($id in 'alpha','beta') {
        $local = (& $find @selection -Scope $id -RecordId F-1).result
        if (!$local.text.Contains("The $id label") -or (Test-Path "$team/$id/.governance/databases")) { throw 'Member routing error.' }
    }
    if ((& $find @selection -Scope team -RecordId F-1).result.text) { throw 'Read crossed owner boundary.' }
    if (!((& $find @selection -Query 'fallback').result.hits | Where-Object Scope -ceq 'team')) { throw 'Search lost the issue.' }
    Assert-Denied { & $find @selection -Scope team -RecordId '../outside' }
    Assert-Denied { & $find @selection -Query trigger -ListBlocks }
    Assert-Denied { & $find -RuntimeRoot $parameters.RuntimeRoot -InstallationId global -Review $review -ListBlocks }
    $member = "$team/alpha/docs/FINDINGS.md"
    $saved = [IO.File]::ReadAllBytes($member)
    [IO.File]::WriteAllText($member,[IO.File]::ReadAllText($member).Replace('alpha label','other label'))
    Assert-Denied { & $find @selection -ListBlocks }
    Assert-Denied { & $find @selection -Scope team -RecordId $issues[0].id }
    [IO.File]::WriteAllBytes($member,$saved)
    $absent = "$team/beta/docs/FINDINGS.md"
    $beta = [IO.File]::ReadAllBytes($absent)
    [IO.File]::Delete($absent)
    Assert-Denied { & $find @selection -ListBlocks }
    Assert-Denied { & $find @selection -Scope beta -RecordId F-1 }
    [IO.File]::WriteAllBytes($absent,$beta)
    if ((& $find @selection -ListBlocks).result.blocks.Count -ne 6) { throw 'Restored review failed.' }
    $approval.scopes = @($approval.scopes | Where-Object id -ne 'beta')
    Write-ExampleJson "$review/review.json" $approval
    Assert-Denied { & $find @selection -ListBlocks }
    if ((Test-Path "$runtime/databases") -or (Test-Path "$team/.git")) { throw 'Unexpected global instance or root repository.' }
    'PASS managed scripts, one store, three scopes, six blocks, one integration issue, scoped IDs, FTS, changed and incomplete reviews'
} finally {
    $temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
    if ([IO.Path]::GetDirectoryName($base) -ne $temp -or [IO.Path]::GetFileName($base) -notlike 'vaw-foundation-*' -or
        (Get-Item -Force -LiteralPath $base).LinkType -or
        (Get-ChildItem -LiteralPath $base -Force -Recurse -Attributes ReparsePoint)) { throw 'Unsafe test cleanup.' }
    # Git stores loose objects read-only on Windows.
    Remove-Item -LiteralPath $base -Force -Recurse
}
