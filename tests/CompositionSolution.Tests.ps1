#Requires -Version 7.5
# Exercise existing checkouts only. Never acquire sources or materialize the plan.
param([string]$Root, [string]$DefinitionRoot, [ValidateSet('development','qualified')][string]$Mode='qualified')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$Root -and !$DefinitionRoot) { return 'SKIP: supply -Root and -DefinitionRoot for a live solution check.' }
if (!$Root -or !$DefinitionRoot) { throw 'Both roots are required.' }
$Root = (Resolve-Path -LiteralPath $Root).Path
$DefinitionRoot = (Resolve-Path -LiteralPath $DefinitionRoot).Path
$runtime = Split-Path -Parent $PSScriptRoot
foreach ($part in 'Transaction','Definition','Authority','FreshSources','Requirements') {
    . (Join-Path $runtime "src/VoidAgent.Composition/$part.ps1")
}
. (Join-Path $runtime 'scripts/composition/Solutions.ps1')

$revision = (Get-CompositionGitState $DefinitionRoot).Commit
$inputSet = Read-CompositionDefinition $DefinitionRoot $revision
$sources = @(Get-CompositionSources -Root $Root -Definition $inputSet.Definition -RequireClean:($Mode -eq 'qualified'))
$members = Get-CompositionMemberMap $inputSet $sources $Mode
foreach ($source in $inputSet.Definition.sources) {
    $current = $members[$source.id]
    if ((Get-CompositionGitState $current).Commit -cne $source.commit) { throw 'Unpinned source.' }
    & git --no-optional-locks --no-lazy-fetch -C $current diff --quiet HEAD --
    if ($LASTEXITCODE) { throw 'Tracked files differ from the reviewed source.' }
    $tree = @(& git --no-optional-locks --no-lazy-fetch -C $current ls-tree -r -l $source.commit)
    if ($LASTEXITCODE -or !$tree.Count -or @($tree -cnotmatch '^100(?:644|755) blob [a-f0-9]{40}\s+([0-9]+)\t').Count) {
        throw 'Unmaterializable source tree.'
    }
}
$packages = @(Get-CompositionPackages $Root $inputSet.Definition $members qualified)
$recipe = Join-Path $DefinitionRoot 'recipes/solution.json'
$output = Join-Path $Root 'Integration'
$plan = New-VawCompositionSolutionPlan $Root $recipe $members $output
Assert-CompositionInputs $plan $members $inputSet.Recipe $recipe
if ($plan.Inputs[$recipe] -ne $inputSet.Definition.recipeSha256) { throw 'Recipe drift.' }

# Only declared local SDK selections may be ignored by Git. Packages are pinned separately.
$optional = @{}
foreach ($item in $inputSet.Recipe.managed) {
    if ($item['verifyFileHash']) {
        $optional.Add([IO.Path]::GetFullPath($item.verifyFileHash.properties,$members[$item.member]), $true)
    }
}
$tracked = 0
$private = @()
$remaining = @($plan.Inputs.Keys | Where-Object { $_ -ne $recipe -and ![IO.Path]::GetRelativePath($Root,$_).StartsWith('SDKs\') })
foreach ($member in $members.Values) {
    $paths = @(foreach ($path in $remaining) {
        if (!$path.StartsWith("$member\",[StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($optional.ContainsKey($path)) { $private += [IO.Path]::GetRelativePath($Root,$path); continue }
        [IO.Path]::GetRelativePath($member,$path).Replace('\','/')
    })
    if (!$paths.Count) { throw "No source inputs in '$member'." }
    $index = @(& git --no-optional-locks --no-lazy-fetch --literal-pathspecs -C $member ls-files -- @paths)
    if ($LASTEXITCODE) { throw "Cannot inspect source index in '$member'." }
    foreach ($name in $paths) { if ($name -cnotin $index) { throw "Untracked solution input '$member/$name'." } }
    $tracked += $paths.Count
}
if ($tracked + $private.Count -ne $remaining.Count) { throw 'A solution input is outside the selected members.' }

$files = @{}
foreach ($file in $plan.Files) {
    $text = [Text.Encoding]::UTF8.GetString($file.Bytes)
    if ($text -match '(?i)(\.governance|(?<![A-Z])[A-Z]:[\\/])') { throw "Machine-specific output '$($file.Path)'." }
    $files.Add((Assert-VawSolutionPath $output $file.Path -Output), $text)
}
[xml]$solution = $files[(Join-Path $output $plan.Solution)]
$filter = (Read-CompositionJson $files[(Join-Path $output $plan.Filter)]).solution
if ($filter.path -cne $plan.Solution) { throw 'Filter targets another solution.' }
$projects = @{}
foreach ($node in $solution.SelectNodes('/Solution//Project')) {
    $path = [IO.Path]::GetFullPath($node.Path,$output)
    if (!$files.ContainsKey($path) -and !$plan.Inputs.Contains($path)) { throw "Unknown project '$path'." }
    $projects.Add($path, $true)
}
$daily = @{}
foreach ($name in $filter.projects) {
    $path = [IO.Path]::GetFullPath($name,$output)
    if (!$projects.ContainsKey($path)) { throw "Unknown filter entry '$name'." }
    $daily.Add($path, $true)
}
foreach ($edge in $solution.SelectNodes('//BuildDependency')) {
    if (!$projects.ContainsKey([IO.Path]::GetFullPath($edge.Project,$output))) { throw 'Broken build dependency.' }
}
$references = 0
foreach ($path in $projects.Keys) {
    [xml]$project = if ($files.ContainsKey($path)) { $files[$path] } else { [IO.File]::ReadAllText($path) }
    foreach ($edge in $project.SelectNodes('//*[local-name()="ProjectReference"]/@Include')) {
        $value = $edge.Value
        if ($value -match '^\$\((\w+)\)[\\/](.+)$') {
            $value = Join-Path $members[$inputSet.Recipe.referenceProperties[$Matches[1]]] $Matches[2]
        }
        if (!$projects.ContainsKey([IO.Path]::GetFullPath($value,[IO.Path]::GetDirectoryName($path)))) { throw "Broken project reference '$value'." }
        $references++
    }
}
if ($projects.Count -ne $plan.ProjectCount -or $daily.Count -ne $plan.FilterCount -or $references -ne $plan.ReferenceCount) {
    throw 'Project, filter or reference count mismatch.'
}
$rejected = $false
try { $null = Get-VawSolutionTools $Root '0.0.0' }
catch { if ($_.Exception.Message -ne 'Missing pinned .NET SDK 0.0.0.') { throw }; $rejected = $true }
if (!$rejected) { throw 'Absent toolchain accepted.' }
[pscustomobject]@{
    Mode=$Mode; Members=$members.Count; Packages=$packages.Count; Tracked=$tracked; OptionalSelection=$private
    Projects=$projects.Count; Filter=$daily.Count; References=$references; MissingToolRejected=$rejected
}
