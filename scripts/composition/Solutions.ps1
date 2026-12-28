# Read-only solution planner. Native wrappers describe CMake tasks. No configure, restore or build runs here.
function Assert-VawSolutionPath {
    param([string]$Root, [string]$Path, [switch]$Output)
    $rootPath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
    $full = [IO.Path]::GetFullPath($Path, $rootPath)
    if (!$full.StartsWith($rootPath + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Solution path escapes its root: $Path"
    }
    for ($p = $full; $p; $p = [IO.Path]::GetDirectoryName($p)) {
        try { $attrs = [IO.File]::GetAttributes($p) }
        catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
            if ($Output) { continue }
            throw "Missing solution input: $p"
        }
        if ($attrs -band [IO.FileAttributes]::ReparsePoint) { throw "Solution path contains a link: $p" }
    }
    $full
}

function Get-VawSolutionTools {
    param([string]$WorkspaceRoot, [string]$SdkVersion)
    $locator = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Microsoft Visual Studio/Installer/vswhere.exe'
    if (![IO.File]::Exists($locator)) { throw 'Visual Studio locator unavailable.' }
    $vs = & $locator -latest -products '*' -version '[18.0,19.0)' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 Microsoft.VisualStudio.Component.VC.CMake.Project -property installationPath
    if (!$vs -or $LASTEXITCODE) { throw 'Visual Studio 2026 x64 C++ and CMake are required.' }
    $cmake = Join-Path $vs 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe'
    $msbuild = Join-Path $vs 'MSBuild/Current/Bin/MSBuild.exe'
    $toolset = [IO.File]::ReadAllText((Join-Path $vs 'VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt')).Trim()
    $compiler = Join-Path $vs "VC/Tools/MSVC/$toolset/bin/Hostx64/x64/cl.exe"
    $dotnet = (Get-Command dotnet.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    if ($SdkVersion) {
        if ($SdkVersion -notmatch '^\d+\.\d+\.\d+$') { throw 'Unsupported .NET SDK pin.' }
        $roots = @([IO.Path]::GetDirectoryName($dotnet), $env:DOTNET_ROOT, (Join-Path $WorkspaceRoot ".local/dotnet-sdk-$SdkVersion"))
        $root = $roots | Where-Object { $_ -and [IO.File]::Exists((Join-Path $_ "sdk/$SdkVersion/MSBuild.dll")) } | Select-Object -First 1
        if (!$root) { throw "Missing pinned .NET SDK $SdkVersion." }
        $dotnet = Join-Path $root 'dotnet.exe'
    }
    $python = (Get-Command python.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $tools = [ordered]@{ CMake=$cmake; MSBuild=$msbuild; Compiler=$compiler; DotNet=$dotnet; Python=$python }
    foreach ($file in $tools.Values) {
        if (![IO.File]::Exists($file)) { throw "Required tool unavailable: $file" }
    }
    $tools['CompilerVersion'] = [Diagnostics.FileVersionInfo]::GetVersionInfo($compiler).FileVersion
    $tools['CMakeVersion'] = (& $cmake --version | Select-Object -First 1)
    if ($tools.CMakeVersion -notmatch '^cmake version 4\.(?:[2-9]|\d{2,})\.') { throw 'CMake 4.2+ with Visual Studio 2026 support required.' }
    $tools['DotNetSdk'] = $SdkVersion
    $tools
}

# Only support the concrete declarations represented by this recipe format. This does not evaluate CMake.
function Get-VawNativeDeclarations {
    param($Spec, [string]$Source)
    $targets = [ordered]@{}
    function Add-DeclaredTarget([string]$Name, [string]$File, [bool]$Daily) {
        if ($Name -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' -or $targets.Contains($Name)) {
            throw "Invalid or duplicate build target: $Name"
        }
        $targets.Add($Name, @{ File=$File; Daily=$Daily })
    }
    $targetPattern = '(?m)^\s*add_(?:executable|library|custom_target)\s*\(\s*([A-Za-z0-9_][A-Za-z0-9_.-]*)(?=[\s)])(?!\s+(?:INTERFACE|ALIAS|IMPORTED)\b)'
    foreach ($path in $Spec.declarations.Keys) {
        $file = Assert-VawSolutionPath $Source $path
        $contents = Read-SolutionText $file
        $declared = @([regex]::Matches($contents, $targetPattern) | ForEach-Object { $_.Groups[1].Value })
        foreach ($name in $Spec.declarations[$path]) {
            if ($name -cnotin $declared) { throw "Missing CMake declaration for $name in $path." }
            Add-DeclaredTarget $name $file $true
        }
    }
    if ($Spec['subprojects']) {
        $group = $Spec.subprojects
        $parent = Assert-VawSolutionPath $Source $group.directory
        $index = Read-SolutionText (Join-Path $parent 'CMakeLists.txt')
        $definition = Read-SolutionText (Assert-VawSolutionPath $Source $group.definition)
        $command = [regex]::Escape($group.function)
        if ($definition -cnotmatch "(?m)^\s*function\($command\s+(\w+)\)") { throw 'Missing CMake target function.' }
        $argument = [regex]::Escape('$' + '{' + $Matches[1] + '}')
        $suffixes = [regex]::Matches($definition, "(?m)^\s*add_(?:executable|library)\(\s*$argument([\w-]*)(?=\s)")
        $children = [regex]::Matches($index, '(?m)^\s*add_subdirectory\(([\w-]+)\)')
        if (!$suffixes.Count -or !$children.Count) { throw 'Missing native subproject declarations.' }
        foreach ($child in $children) {
            $file = Join-Path $parent ($child.Groups[1].Value + '/CMakeLists.txt')
            $contents = Read-SolutionText $file
            if ($contents -cmatch "(?m)^\s*$command\(([\w-]+)\s") {
                $name = $Matches[1]
                foreach ($suffix in $suffixes) { Add-DeclaredTarget ($name + $suffix.Groups[1].Value) $file $true }
            } elseif ($contents -cmatch $targetPattern) {
                Add-DeclaredTarget $Matches[1] $file $true
            } else { throw "Unsupported native subproject in $file." }
        }
    }
    if ($Spec['tests']) {
        $test = $Spec.tests
        $file = Assert-VawSolutionPath $Source $test.file
        $contents = Read-SolutionText $file
        foreach ($match in [regex]::Matches($contents, $targetPattern)) { Add-DeclaredTarget $match.Groups[1].Value $file $false }
        if ($test['rangeVariable']) {
            $key = [regex]::Escape($test.rangeVariable)
            if ($contents -cnotmatch "(?m)^\s*foreach\($key RANGE 0 (\d+)\)" -or [int]$Matches[1] -gt 256) { throw 'Invalid native test range.' }
            $last = [int]$Matches[1]
            if ($contents -cnotmatch ('(?m)^\s*add_library\(([\w-]+)\$\{' + $key + '\}\s')) { throw 'Missing native test range target.' }
            $prefix = $Matches[1]
            foreach ($i in 0..$last) { Add-DeclaredTarget "$prefix$i" $file $false }
        }
        if ($test['caseList']) {
            $list = [regex]::Escape($test.caseList)
            $variable = [regex]::Escape($test.caseTarget)
            if ($contents -cnotmatch "(?m)^\s*set\($list ([\w -]+)\)") { throw 'Missing native test cases.' }
            $cases = $Matches[1].Trim() -split '\s+'
            if ($contents -cnotmatch ('(?m)^\s*add_library\(\$\{' + $variable + '\}\s') -or
                $contents -cnotmatch ('(?m)^\s*set\(' + $variable + ' ([\w-]+)\$\{\w+\}\)')) { throw 'Missing native test case target.' }
            $prefix = $Matches[1]
            foreach ($case in $cases) { Add-DeclaredTarget "$prefix$case" $file $false }
        }
    }
    if (!$targets.Contains($Spec.primary)) { throw 'The primary CMake target has no declaration.' }
    foreach ($name in $Spec['companions']) {
        if (!$targets.Contains($name) -or $name -eq $Spec.primary) { throw "Invalid companion target $name." }
        $targets.Remove($name)
    }
    if ($Spec['configureProject']) { Add-DeclaredTarget 'ZERO_CHECK' (Join-Path $Source 'CMakeLists.txt') $true }
    $targets
}

function New-VawCompositionSolutionPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorkspaceRoot,
        [Parameter(Mandatory)][string]$RecipePath,
        [Parameter(Mandatory)][Collections.IDictionary]$Members,
        [Parameter(Mandatory)][string]$OutputRoot
    )
    $WorkspaceRoot = [IO.Path]::GetFullPath($WorkspaceRoot)
    $OutputRoot = Assert-VawSolutionPath $WorkspaceRoot $OutputRoot -Output
    $RecipePath = [IO.Path]::GetFullPath($RecipePath)
    $inputs = [ordered]@{}
    $files = [ordered]@{}
    $projects = [ordered]@{}
    $roots = @{}
    $primary = @{}
    function Read-SolutionText([string]$Path, [switch]$Digest, [string]$Root = $WorkspaceRoot) {
        $path = Assert-VawSolutionPath $Root $Path
        $bytes = [IO.File]::ReadAllBytes($path)
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
        if ($inputs.Contains($path) -and $inputs[$path] -ne $hash) { throw "Solution input changed: $path" }
        $inputs[$path] = $hash
        if ($Digest) { return $hash }
        [Text.UTF8Encoding]::new($false, $true).GetString($bytes).TrimStart([char]0xFEFF)
    }
    function Add-SolutionFile([string]$Name, [string]$Text) {
        $path = Assert-VawSolutionPath $OutputRoot $Name -Output
        $files.Add($path, [pscustomobject]@{ Path=$Name; Bytes=[Text.Encoding]::UTF8.GetBytes($Text.Replace("`r`n","`n").TrimEnd() + "`n") })
    }
    function Add-Project([string]$Path, [string]$Folder, [bool]$Daily, [bool]$Build, [bool]$Startup, [string]$Requires) {
        if ($Folder -notmatch '^[\w.-]+(/[\w.-]+)*$') { throw "Invalid solution folder: $Folder" }
        $relative = [IO.Path]::GetRelativePath($OutputRoot, $Path).Replace('\','/')
        $projects.Add($Path, @{ Name=$relative; Folder=$Folder; Daily=$Daily; Build=$Build; Startup=$Startup; Requires=$Requires })
    }
    function Get-MemberRoot([string]$Key) {
        if (!$roots.ContainsKey($Key)) { throw "Unknown solution member: $Key" }
        $roots[$Key]
    }
    function Get-XmlText([string]$Value) { [Security.SecurityElement]::Escape($Value) }

    foreach ($key in $Members.Keys) {
        if ($key -notmatch '^[\w.-]+$') { throw "Invalid solution member key: $key" }
        $roots[$key] = Assert-VawSolutionPath $WorkspaceRoot $Members[$key]
    }
    $recipe = Read-SolutionText $RecipePath -Root ([IO.Path]::GetDirectoryName($RecipePath)) | ConvertFrom-Json -AsHashtable
    if ($recipe.schemaVersion -ne 1 -or $recipe.name -notmatch '^[\w-][\w.-]*$' -or !$recipe.configurations.Count) { throw 'Invalid solution recipe.' }
    foreach ($path in $recipe.requiredFiles) {
        if ($path -notmatch '^SDKs/[\w./-]+$' -or $path.Contains('..')) { throw "Invalid SDK input: $path" }
        $null = Read-SolutionText $path -Digest
    }
    foreach ($pair in $recipe['catalogDigests']) {
        $manifest = Read-SolutionText $pair.manifest | ConvertFrom-Json -AsHashtable
        if ($manifest[$pair.key] -ne (Read-SolutionText $pair.file -Digest)) { throw "Catalog digest mismatch: $($pair.file)" }
    }
    $baseline = $null
    if ($recipe['baseline']) {
        $selection = $recipe.baseline
        $baseline = Read-SolutionText (Assert-VawSolutionPath (Get-MemberRoot $selection.member) $selection.source) | ConvertFrom-Json -AsHashtable
        if ($baseline.productVersion -notmatch '^\d+(\.\d+){3}$' -or $baseline.sdkId -notmatch '^[a-f0-9]{64}$' -or
            $baseline.catalogSha256 -notmatch '^[a-f0-9]{64}$' -or $baseline.profile -notmatch '^[\w.-]+$' -or
            $baseline.configuration -cnotin $recipe.configurations) { throw 'Invalid SDK baseline selection.' }
        $directory = $selection.root + '/' + $baseline.productVersion + '/' + $baseline.sdkId.Substring(0,8) + '-' + $baseline.catalogSha256.Substring(0,8)
        $baselineRoot = Assert-VawSolutionPath $WorkspaceRoot $directory
        $manifest = Join-Path $baselineRoot 'sdk.json'
        $catalog = Read-SolutionText $manifest | ConvertFrom-Json -AsHashtable
        if ($inputs[$manifest] -ne $baseline.catalogSha256 -or $catalog.sdkId -ne $baseline.sdkId -or
            $catalog.productVersion -ne $baseline.productVersion -or
            !($catalog.profiles | Where-Object { $_.profile -ceq $baseline.profile -and $_.configuration -ceq $baseline.configuration })) {
            throw 'SDK catalog does not match the selected consumer baseline.'
        }
        foreach ($name in $selection.requiredFiles) { $null = Read-SolutionText (Assert-VawSolutionPath $baselineRoot $name) -Digest }
    }
    $sdkVersion = ''
    $sdkProperties = [ordered]@{}
    foreach ($spec in $recipe.managed) {
        $member = Get-MemberRoot $spec.member
        $globalJson = Join-Path $member 'global.json'
        if ([IO.File]::Exists($globalJson)) {
            $pin = (Read-SolutionText $globalJson | ConvertFrom-Json -AsHashtable).sdk
            if ($pin['rollForward'] -eq 'disable') {
                if ($sdkVersion -and $sdkVersion -ne $pin.version) { throw 'Conflicting pinned .NET SDK versions.' }
                $sdkVersion = $pin.version
            }
        }
        if ($spec['verifyFileHash']) {
            # Resolve only simple literal properties from the local selection. Never evaluate arbitrary MSBuild.
            $selection = $spec.verifyFileHash
            $propsFile = Assert-VawSolutionPath $member $selection.properties -Output
            $hasProps = [IO.File]::Exists($propsFile)
            if ($hasProps) { [xml]$props = Read-SolutionText $propsFile }
            $catalogPath = Assert-VawSolutionPath $WorkspaceRoot $selection.catalog
            $catalog = Read-SolutionText $catalogPath | ConvertFrom-Json -AsHashtable
            if ($inputs[$catalogPath] -ne $selection.sha256) { throw 'Managed SDK catalog mismatch.' }
            $sdkRoot = [IO.Path]::GetDirectoryName($catalogPath)
            $pins = @{ 'sdk.json'=$selection.sha256 }
            foreach ($entry in $catalog.files) { $pins.Add($entry.path, $entry.sha256) }
            [xml]$contract = Read-SolutionText (Assert-VawSolutionPath $member $spec.verifyFileHash.targets)
            $checks = $contract.SelectNodes('//VerifyFileHash')
            if (!$checks.Count) { throw 'Missing SDK file checks.' }
            foreach ($check in $checks) {
                if ($check.File -notmatch '^\$\((\w+)\)/([\w./-]+)$') { throw 'Unsupported SDK file.' }
                $rootKey = $Matches[1]
                $sdkFile = $Matches[2]
                if ($check.Hash -notmatch '^\$\((\w+)\)$') { throw 'Unsupported SDK selection.' }
                $hashKey = $Matches[1]
                if ($pins[$sdkFile] -ne (Read-SolutionText (Assert-VawSolutionPath $sdkRoot $sdkFile) -Digest)) { throw "SDK digest mismatch: $sdkFile" }
                if ($hasProps -and ([string]$props.Project.PropertyGroup.$rootKey -ne $sdkRoot -or
                    [string]$props.Project.PropertyGroup.$hashKey -ne $pins[$sdkFile])) { throw "Local SDK selection differs: $sdkFile" }
                $sdkProperties[$rootKey] = $sdkRoot
                $sdkProperties[$hashKey] = $pins[$sdkFile]
            }
        }
        $source = Assert-VawSolutionPath $member $spec.source
        if ($source.EndsWith('.slnx')) {
            [xml]$solution = Read-SolutionText $source
            $items = $solution.SelectNodes('/Solution//Project')
            if (!$items.Count) { throw "No managed projects: $source" }
            foreach ($item in $items) {
                $file = Assert-VawSolutionPath $member ([IO.Path]::GetFullPath($item.Path, [IO.Path]::GetDirectoryName($source)))
                if (!$file.EndsWith('.csproj')) { throw "Unsupported managed project: $file" }
                Add-Project $file $spec.folder (!$file.EndsWith('.Tests.csproj')) $true $false ''
            }
        } elseif ($source.EndsWith('.csproj')) {
            Add-Project $source $spec.folder $true $true ([bool]$spec['startup']) ''
        } else { throw "Unsupported managed solution input: $source" }
    }
    $tools = Get-VawSolutionTools $WorkspaceRoot $sdkVersion
    $groups = if ($recipe['groups']) { $recipe.groups } else { '*' }
    $configs = foreach ($group in $groups) {
        if ($group -ne '*' -and $group -notmatch '^\w+$') { throw 'Invalid solution group.' }
        foreach ($mode in $recipe.configurations) {
            if ($mode -cnotin 'Debug','Release') { throw 'Unsupported solution configuration.' }
            $type = if ($group -eq @($groups)[0]) { $mode } else { "$group $mode" }
            @{ Type=$type; Group=$group; Mode=$mode }
        }
    }
    $projectModes = foreach ($mode in $recipe.configurations) {
        "    <ProjectConfiguration Include=`"$mode|x64`"><Configuration>$mode</Configuration><Platform>x64</Platform></ProjectConfiguration>"
    }
    foreach ($spec in $recipe.native) {
        $key = $spec.member
        $source = Get-MemberRoot $key
        if ($spec['source']) { $source = Assert-VawSolutionPath $source $spec.source }
        $targets = Get-VawNativeDeclarations $spec $source
        $folder = "native/$key"
        $base = Join-Path $OutputRoot $folder
        $sourcePath = [IO.Path]::GetRelativePath($base, $source)
        if ($sourcePath -notmatch '^[\w .\\/-]+$') { throw "Unsupported native source path: $sourcePath" }
        $arguments = foreach ($option in $spec.options.Keys) {
            $value = $spec.options[$option]
            if ($option -notmatch '^\w+$' -or $value -notmatch '^(@\w+/)?[\w./-]+$' -or $value.Contains('..')) { throw "Invalid CMake option: $option" }
            if ($value -eq '@baseline/profile') { $value = $baseline.profile }
            if ($value -eq '@baseline/root') { $value = '@workspace/' + [IO.Path]::GetRelativePath($WorkspaceRoot, $baselineRoot).Replace('\','/') }
            if ($value -match '^@build/(.+)$') {
                $value = '$(CompositionBuildRoot)\' + $Matches[1].Replace('/','\')
            } elseif ($value.StartsWith('@')) {
                if ($value -match '^@member/([^/]+)/(.+)$') {
                    $path = Assert-VawSolutionPath (Get-MemberRoot $Matches[1]) $Matches[2]
                } elseif ($value -match '^@workspace/(SDKs/.+)$') {
                    $path = Assert-VawSolutionPath $WorkspaceRoot $Matches[1]
                } else { throw "Unsupported input for $option" }
                $relative = [IO.Path]::GetRelativePath($base, $path)
                if ($relative -notmatch '^[\w .\\/-]+$') { throw "Unsupported native dependency path: $relative" }
                $value = '$(MSBuildThisFileDirectory)' + $relative
            }
            '"-D' + $option + '=' + $value + '"'
        }
        $common = @'
<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <ItemGroup Label="ProjectConfigurations">
{0}
  </ItemGroup>
  <Import Project="$(VCTargetsPath)\Microsoft.Cpp.Default.props" />
  <PropertyGroup Label="Configuration">
    <ConfigurationType>Makefile</ConfigurationType>
  </PropertyGroup>
  <Import Project="$(VCTargetsPath)\Microsoft.Cpp.props" />
  <PropertyGroup>
    <CMakeTool>$(VSInstallDir)Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe</CMakeTool>
    <NativeSource>$(MSBuildThisFileDirectory){1}</NativeSource>
    <HasBuildRoot Condition="$([System.Text.RegularExpressions.Regex]::IsMatch('$(CompositionBuildRoot)', '^[a-zA-Z]:[\\/][^\\/]')) And Exists('$(CompositionBuildRoot)')">true</HasBuildRoot>
    <NMakeBuildCommandLine>echo Provide an existing registered CompositionBuildRoot &amp; exit /b 1</NMakeBuildCommandLine>
    <NMakeReBuildCommandLine>$(NMakeBuildCommandLine)</NMakeReBuildCommandLine>
    <NMakeCleanCommandLine>$(NMakeBuildCommandLine)</NMakeCleanCommandLine>
  </PropertyGroup>
  <PropertyGroup Condition="'$(HasBuildRoot)' == 'true'">
    <NativeBuild>$(CompositionBuildRoot)\{2}</NativeBuild>
    <Configure>"$(CMakeTool)" -S "$(NativeSource)" -B "$(NativeBuild)" -G "Visual Studio 18 2026" -A x64 -T host=x64 -DFETCHCONTENT_FULLY_DISCONNECTED=ON {3}</Configure>
    <CompileCommand>"$(CMakeTool)" --build "$(NativeBuild)" --config "$(Configuration)" --parallel 2 --target $(NativeTargets)</CompileCommand>
    <NMakeBuildCommandLine>$(Configure) &amp;&amp; $(CompileCommand)</NMakeBuildCommandLine>
    <NMakeReBuildCommandLine>$(Configure) &amp;&amp; $(CompileCommand) --clean-first</NMakeReBuildCommandLine>
    <NMakeCleanCommandLine>"$(CMakeTool)" --build "$(NativeBuild)" --config "$(Configuration)" --target clean</NMakeCleanCommandLine>
    <NMakeBuildCommandLine Condition="'$(NativeTargets)' == 'ZERO_CHECK'">$(Configure)</NMakeBuildCommandLine>
    <NMakeReBuildCommandLine Condition="'$(NativeTargets)' == 'ZERO_CHECK'">$(Configure)</NMakeReBuildCommandLine>
  </PropertyGroup>
  <Target Name="RequireCompositionRoot" BeforeTargets="PrepareForBuild;Build;Rebuild;Clean;ClCompile">
    <Error Condition="'$(HasBuildRoot)' != 'true'" Text="Provide an existing absolute CompositionBuildRoot for the registered build." />
  </Target>
  <Import Project="$(VCTargetsPath)\Microsoft.Cpp.targets" />
</Project>
'@ -f ($projectModes -join "`n"), $sourcePath, $key, ($arguments -join ' ')
        Add-SolutionFile "$folder/CMake.targets" $common
        foreach ($name in $targets.Keys) {
            $target = $targets[$name]
            $isPrimary = $name -ceq $spec.primary
            $buildNames = if ($isPrimary) { (@($name) + @($spec['companions'])) -join ' ' } else { $name }
            $identifier = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$key/$name"))
            $guid = [guid]::new([byte[]]$identifier[0..15]).ToString('B')
            $path = "$folder/$name.vcxproj"
            $file = Join-Path $OutputRoot $path
            if ($isPrimary) { $primary.Add($key, $file) }
            $requires = if ($isPrimary) { [string]$spec['requires'] } else { '' }
            $section = if ($target.Daily) { $spec.folder } else { $spec.folder + '/Tests' }
            $declaration = [IO.Path]::GetRelativePath($base, $target.File)
            $wrapper = @'
<Project DefaultTargets="Build" xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <PropertyGroup Label="Globals">
    <ProjectGuid>{0}</ProjectGuid>
    <Keyword>MakeFileProj</Keyword>
    <ProjectName>{1}</ProjectName>
    <NativeTargets>{2}</NativeTargets>
  </PropertyGroup>
  <ItemGroup><None Include="{3}" /></ItemGroup>
  <Import Project="CMake.targets" />
</Project>
'@ -f $guid, $name, $buildNames.Trim(), (Get-XmlText $declaration)
            Add-SolutionFile $path $wrapper
            Add-Project $file $section $target.Daily $isPrimary $false $requires
            $projects[$file].Id = $guid.Trim('{}')
        }
    }

    $references = [Collections.Generic.List[object]]::new()
    foreach ($file in $projects.Keys) {
        if (!$file.EndsWith('.csproj')) { continue }
        [xml]$project = Read-SolutionText $file
        $dir = [IO.Path]::GetDirectoryName($file)
        foreach ($node in $project.SelectNodes('//*[local-name()="ProjectReference" and @Include]')) {
            $path = $node.Include
            if ($path -match '^\$\((\w+)\)[\\/](.+)$') {
                $prop = $Matches[1]
                $suffix = $Matches[2]
                if (!$recipe['referenceProperties'] -or !$recipe.referenceProperties[$prop]) { throw "Unresolved project reference: $path" }
                $path = Assert-VawSolutionPath (Get-MemberRoot $recipe.referenceProperties[$prop]) $suffix
            } else {
                $path = Assert-VawSolutionPath $WorkspaceRoot ([IO.Path]::GetFullPath($path, $dir))
            }
            if (!$projects.Contains($path)) { throw "Referenced project missing from solution: $path" }
            $references.Add(@{ From=$file; To=$path })
        }
    }
    $solutionName = $recipe.name + '.slnx'
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('<Solution>')
    $lines.Add('  <Configurations>')
    foreach ($entry in $configs) { $lines.Add('    <BuildType Name="' + $entry.Type + '" />') }
    $lines.Add('    <Platform Name="x64" />')
    $lines.Add('  </Configurations>')
    $daily = [Collections.Generic.List[string]]::new()
    foreach ($folder in ($projects.Values.Folder | Sort-Object -Unique)) {
        $lines.Add('  <Folder Name="/' + $folder + '/">')
        foreach ($item in $projects.Values) {
            if ($item.Folder -ne $folder) { continue }
            if ($item.Daily) { $daily.Add($item.Name.Replace('/','\')) }
            $attributes = if ($item['Id']) { ' Id="' + $item.Id + '"' } elseif ($item.Startup) { ' DefaultStartup="true"' } else { '' }
            $lines.Add('    <Project Path="' + (Get-XmlText $item.Name) + '"' + $attributes + '>')
            if ($item.Requires) {
                if (!$primary.ContainsKey($item.Requires)) { throw "Missing native dependency: $($item.Requires)" }
                $dependency = $projects[$primary[$item.Requires]].Name
                $lines.Add('      <BuildDependency Project="' + (Get-XmlText $dependency) + '" />')
            }
            if ($item.Name.EndsWith('.csproj')) { $lines.Add('      <Platform Solution="*|x64" Project="Any CPU" />') }
            foreach ($entry in $configs) {
                $selection = $entry.Type + '|x64'
                if ($entry.Mode -ne $entry.Type) { $lines.Add('      <BuildType Solution="' + $selection + '" Project="' + $entry.Mode + '" />') }
                if (!$item.Build -or ($entry.Group -ne '*' -and $entry.Group -ne $folder.Split('/')[0])) {
                    $lines.Add('      <Build Solution="' + $selection + '" Project="false" />')
                }
            }
            $lines.Add('    </Project>')
        }
        $lines.Add('  </Folder>')
    }
    $lines.Add('</Solution>')
    if (!$daily.Count) { throw 'The solution filter is empty.' }
    Add-SolutionFile $solutionName ($lines -join "`n")
    $filterName = $recipe.name + '.slnf'
    $filter = [ordered]@{ solution=[ordered]@{ path=$solutionName; projects=$daily.ToArray() } }
    Add-SolutionFile $filterName ($filter | ConvertTo-Json -Depth 5)
    [pscustomobject]@{
        Files=@($files.Values); Inputs=$inputs; Tools=$tools; SdkProperties=$sdkProperties
        Solution=$solutionName; Filter=$filterName; ProjectCount=$projects.Count; FilterCount=$daily.Count
        ReferenceCount=$references.Count; WorkspaceRoot=$WorkspaceRoot; OutputRoot=$OutputRoot
    }
}

function Test-VawCompositionSolution {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorkspaceRoot,
        [Parameter(Mandatory)][string]$OutputRoot,
        [Parameter(Mandatory)]$Plan
    )
    $OutputRoot = Assert-VawSolutionPath $WorkspaceRoot $OutputRoot
    if ($Plan.OutputRoot -ne $OutputRoot -or $Plan.WorkspaceRoot -ne [IO.Path]::GetFullPath($WorkspaceRoot)) { throw 'Solution plan root mismatch.' }
    foreach ($path in $Plan.Inputs.Keys) {
        $file = Assert-VawSolutionPath ([IO.Path]::GetDirectoryName($path)) $path
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $Plan.Inputs[$path]) { throw "Solution input changed: $file" }
    }
    foreach ($file in $Plan.Files) {
        $path = Assert-VawSolutionPath $OutputRoot $file.Path
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($file.Bytes))
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $hash) { throw "Solution output differs from plan: $path" }
    }
    $filterFile = Assert-VawSolutionPath $OutputRoot $Plan.Filter
    $filter = [IO.File]::ReadAllText($filterFile) | ConvertFrom-Json -AsHashtable
    $solutionFile = Assert-VawSolutionPath $OutputRoot $filter.solution.path
    if ($filter.solution.path -cne $Plan.Solution) { throw 'Unexpected solution in filter.' }
    [xml]$solution = [IO.File]::ReadAllText($solutionFile)
    $paths = @{}
    foreach ($item in $solution.SelectNodes('/Solution//Project')) {
        $path = Assert-VawSolutionPath $WorkspaceRoot ([IO.Path]::GetFullPath($item.Path, $OutputRoot))
        $paths.Add($path, $true)
        if ($path.EndsWith('.vcxproj')) {
            [xml]$project = [IO.File]::ReadAllText($path)
            foreach ($ref in $project.SelectNodes('//*[local-name()="None"]/@Include | //*[local-name()="Import"]/@Project')) {
                $null = Assert-VawSolutionPath $WorkspaceRoot ([IO.Path]::GetFullPath($ref.Value,[IO.Path]::GetDirectoryName($path)))
            }
        }
    }
    foreach ($dep in $solution.SelectNodes('//BuildDependency')) {
        if (!$paths.ContainsKey([IO.Path]::GetFullPath($dep.Project, $OutputRoot))) { throw 'Unresolved solution build dependency.' }
    }
    $daily = @{}
    foreach ($name in $filter.solution.projects) {
        $path = [IO.Path]::GetFullPath($name, $OutputRoot)
        if (!$paths.ContainsKey($path)) { throw "Unknown solution filter project: $name" }
        $daily.Add($path, $true)
    }
    if ($paths.Count -ne $Plan.ProjectCount -or $daily.Count -ne $Plan.FilterCount) { throw 'Unexpected solution project count.' }
    [pscustomobject]@{ ProjectCount=$paths.Count; FilterCount=$daily.Count; ReferenceCount=$Plan.ReferenceCount; Verified=$true }
}
