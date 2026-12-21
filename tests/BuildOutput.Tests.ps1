[CmdletBinding()]
param([string]$Entry = (Join-Path $PSScriptRoot '../scripts/workspace-cleanup.ps1'))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'fixtures/HeldOperations.ps1')
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('vaw-build-output-' + [guid]::NewGuid().ToString('N'))
$project = Join-Path $fixture 'project'
$runs = Join-Path $project '.local/runs'
$policyFile = Join-Path $fixture 'policy.json'
$common = @{PolicyPath=$policyFile;DataRoot=(Join-Path $fixture 'data');StoreRoot=(Join-Path $fixture 'store')}
$checks = 0
function Check([bool]$Pass, [string]$Message) {
    if (!$Pass) { throw $Message }
    $script:checks++
}
function Run($Action, $Arguments, $ErrorLike) {
    $lines = @(& $Entry -Action $Action @common @Arguments)
    $code = $LASTEXITCODE
    $value = ($lines -join [Environment]::NewLine) | ConvertFrom-Json
    if ($ErrorLike) { Check ($code -eq 1 -and $value.message -like $ErrorLike) "Expected '$ErrorLike' from $Action. Got: $lines" }
    else { Check ($code -eq 0) "Failed $Action. Got: $lines" }
    return $value
}
function StartOutput($Name, $Options) {
    $argsForItem = @{WorkRoot=$runs;ItemName=$Name;By='test';Task='build-1';Purpose='Exercise output release'}
    foreach ($key in $Options.Keys) { $argsForItem[$key] = $Options[$key] }
    return Run new-item $argsForItem
}
function Finish($Item, $Outcome='succeeded', $Options=@{}, $ErrorLike) {
    $finishArgs = @{Path=$Item.path;OutputId=$Item.record.outputId;Outcome=$Outcome}
    foreach ($key in $Options.Keys) { $finishArgs[$key] = $Options[$key] }
    return Run finish-output $finishArgs $ErrorLike
}
function WritePolicy { [IO.File]::WriteAllText($policyFile,($policy | ConvertTo-Json -Depth 10)) }
try {
    [void][IO.Directory]::CreateDirectory($runs)
    & git -C $project init -q -b main
    if ($LASTEXITCODE) { throw 'Could not initialize fixture repository.' }
    $p = @{root=$project;workRoots=@('.local/runs')}
    $policy = @{schemaVersion=2;contractId='void.workspace-cleanup/2';mode='delete';projects=@($p);holds=@()}
    WritePolicy
    $create = @{WorkRoot=$runs;ItemName='wrong';By='test';Task='test';Purpose='Fixture';OutputKind='publish'}
    Run new-item $create '*has not selected*' | Out-Null
    $p.releaseBuildOutputs=$true
    WritePolicy
    Run new-item $create '*FinalPath*' | Out-Null
    $create.FinalPath = Join-Path $runs 'other/app.zip'
    Run new-item $create '*outside disposable*' | Out-Null
    $legacy = Run new-item @{WorkRoot=$runs;ItemName='ordinary';By='test';Task='ordinary';Purpose='Ordinary output'}
    Run finish-output @{Path=$legacy.path;OutputId=('0'*32);Outcome='succeeded'} '*record or directory identity mismatch*' | Out-Null

    $a = StartOutput build @{OutputKind='build';TemporaryOnly=$true}
    Set-Content -LiteralPath (Join-Path $a.path 'compile.log') 'compiler diagnostics'
    $movedPath = Join-Path $runs 'renamed-build'
    [IO.Directory]::Move($a.path,$movedPath)
    Run finish-output @{Path=$movedPath;OutputId=$a.record.outputId;Outcome='succeeded'} '*mismatch*' | Out-Null
    [IO.Directory]::Move($movedPath,$a.path)
    $wrong = @{Path=$a.path;OutputId=('0'*32);Outcome='succeeded'}
    Run finish-output $wrong '*mismatch*' | Out-Null
    foreach ($outcome in 'failed','cancelled') {
        Check ((Finish $a $outcome).status -ceq 'retained' -and (Test-Path $a.path)) "$outcome lost evidence."
    }
    $u = Run use @{Path=$a.path;By='another';Task='verification';Purpose='Read the result'}
    Check ((Finish $a).status -ceq 'held' -and (Test-Path $a.path)) 'Declared consumer lost output.'
    Run release @{Path=$a.path;UseId=$u.useId} | Out-Null
    $p.releaseBuildOutputs=$false
    WritePolicy
    Finish $a succeeded @{} '*outside a project work root selected*' | Out-Null
    $p.releaseBuildOutputs=$true
    $policy.mode='report'
    WritePolicy
    Check ((Finish $a).status -ceq 'report_only' -and (Test-Path $a.path)) 'Report mode removed output.'
    $policy.mode='delete'
    $policy.holds=@(@{path=$a.path;reason='Inspect it';date='2026-11-26'})
    WritePolicy
    Check ((Finish $a).status -ceq 'held' -and (Test-Path $a.path)) 'Owner hold was ignored.'
    $policy.holds=@()
    WritePolicy
    $result = Finish $a
    Check ($result.status -ceq 'released' -and !(Test-Path $a.path) -and (Test-Path $legacy.path)) 'Wrong release scope.'
    $receipt = Get-Content -Raw -LiteralPath $result.receipt | ConvertFrom-Json
    $version = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../version.json') | ConvertFrom-Json
    Check ($receipt.platformVersion -ceq $version.version -and $receipt.path -ieq $a.record.registeredPath) 'Invalid output receipt provenance.'
    Check ((Finish $a).status -ceq 'already_absent') 'Release retry failed.'
    $replacement = StartOutput build @{OutputKind='build';TemporaryOnly=$true}
    Finish $a succeeded @{} '*mismatch*' | Out-Null
    Check (Test-Path $replacement.path) 'A replacement directory was removed.'
    $tracked = Join-Path $replacement.path 'tracked.txt'
    Set-Content $tracked 'tracked'
    & git -C $project add -- $tracked
    if ($LASTEXITCODE) { throw 'Could not stage protected file.' }
    Check ((Finish $replacement).status -ceq 'held' -and (Test-Path $tracked)) 'Tracked file escaped protection.'

    $final = Join-Path $project 'packages/tool.zip'
    $item = StartOutput pack @{OutputKind='publish';FinalPath=$final}
    Set-Content (Join-Path $item.path 'staged') 'unique'
    Finish $item succeeded @{} '*does not exist*' | Out-Null
    Check (Test-Path (Join-Path $item.path 'staged')) 'Missing final package lost staging.'
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($final))
    [IO.File]::WriteAllBytes($final,[byte[]]@(1,2,3))
    Finish $item succeeded @{ExpectedSha256=('0'*64)} '*does not match*' | Out-Null
    $digest = (Get-FileHash $final).Hash
    $delivered = Finish $item succeeded @{ExpectedSha256=$digest}
    Check ($delivered.package.sha256 -ieq $digest -and (Get-FileHash $final).Hash -ceq $digest -and !(Test-Path $item.path)) 'Package file was not preserved.'
    $rerun = StartOutput existing @{OutputKind='publish';FinalPath=$final}
    Finish $rerun succeeded @{} '*existing destination*' | Out-Null
    Check ((Finish $rerun succeeded @{ExpectedSha256=$digest}).status -ceq 'released') 'Matching existing package was not accepted.'

    # The primary checkout holds source throughout. Both .NET operations use their own intermediates.
    $csproj = Join-Path $project 'Demo.csproj'
    $sdk = (& dotnet --version) -split '\.'
    if ($LASTEXITCODE) { throw 'A .NET SDK is required for the build/publish fixture.' }
    [IO.File]::WriteAllText($csproj,('<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net' + $sdk[0] + '.0</TargetFramework><OutputType>Exe</OutputType><EnableDefaultCompileItems>false</EnableDefaultCompileItems></PropertyGroup><ItemGroup><Compile Include="Program.cs"/></ItemGroup></Project>'))
    [IO.File]::WriteAllText((Join-Path $project 'Program.cs'),'System.Console.WriteLine("retained package works");')
    $interrupted = StartOutput interrupted @{OutputKind='publish';FinalPath=$final}
    $held = Run use @{Path=$interrupted.path;By='reader';Task='before-crash';Purpose='Exercise recovery'}
    $prepared = Finish $interrupted succeeded @{ExpectedSha256=$digest}
    Check ($prepared.status -ceq 'held') 'Expected a verification receipt before interruption.'
    Run release @{Path=$interrupted.path;UseId=$held.useId} | Out-Null
    # Simulate interruption after the record was removed but before the final directory unlink.
    $claim = @{schemaVersion=1;contractId='void.workspace-cleanup/2';path=$interrupted.path;
        identity=$interrupted.record.folderIdentity;sweepId='prior';outputId=$interrupted.record.outputId;createdAt=[DateTimeOffset]::UtcNow}
    [IO.File]::WriteAllText((Join-Path $interrupted.path 'vaw-delete-claim.json'),($claim | ConvertTo-Json))
    Remove-Item -LiteralPath (Join-Path $interrupted.path 'vaw-item.json')
    $priorState = Get-HeldFixtureSnapshot $fixture
    $plan = Run plan @{}
    $pending = @($plan.items | Where-Object path -EQ $interrupted.path)
    Check ($pending.Count -eq 1 -and 'unfinished_deletion' -cin $pending[0].reasons) 'The plan lost the interrupted output.'
    $sweep = Run sweep @{} 'VAW stabilization hold: use cleanup plan to inspect deletion candidates.'
    Check ($sweep.status -ceq 'error' -and (Get-HeldFixtureSnapshot $fixture) -ceq $priorState) 'General maintenance changed the fixture during the hold.'
    Check ((Finish $interrupted).status -ceq 'released' -and (Get-FileHash $final).Hash -ceq $digest) 'Scoped recovery lost the package.'
    $compiled = StartOutput compile @{OutputKind='build';TemporaryOnly=$true}
    & dotnet build $csproj -c Debug --artifacts-path (Join-Path $compiled.path 'artifacts') --nologo | Out-Host
    if ($LASTEXITCODE) { throw 'Fixture build failed.' }
    Check ((Finish $compiled).status -ceq 'released' -and !(Test-Path $compiled.path)) 'Actual build scratch survived.'
    $publishDir = Join-Path $project 'packages/demo-v1'
    $published = StartOutput publish @{OutputKind='publish';FinalPath=$publishDir}
    & dotnet publish $csproj -c Release --artifacts-path (Join-Path $published.path 'artifacts') -o $publishDir --nologo | Out-Host
    if ($LASTEXITCODE) { throw 'Fixture publish failed.' }
    $before = Run package-info @{Path=$publishDir}
    $use = Run use @{Path=$published.path;By='reader';Task='package-review';Purpose='Inspect intermediates'}
    Check ((Finish $published).status -ceq 'held') 'Could not defer verified publish.'
    Run release @{Path=$published.path;UseId=$use.useId} | Out-Null
    $unexpected = Join-Path $publishDir 'unexpected.txt'
    Set-Content $unexpected 'changed package'
    Finish $published succeeded @{} '*does not match*' | Out-Null
    Remove-Item -LiteralPath $unexpected
    $closed = Finish $published
    $after = Run package-info @{Path=$publishDir}
    Check ($closed.status -ceq 'released' -and !(Test-Path $published.path) -and $before.sha256 -ceq $after.sha256) 'Publish directory changed during release.'
    $printed = & dotnet (Join-Path $publishDir 'Demo.dll')
    Check ($LASTEXITCODE -eq 0 -and $printed -ceq 'retained package works') 'Published package did not run after cleanup.'
    $root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
    $profiles = Join-Path $fixture 'profiles'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles') -Destination $profiles -Recurse
    $profile = Join-Path $profiles 'sample/profile.json'
    $compositionFile = Join-Path $profiles 'sample/composition.json'
    $composition = Get-Content -Raw -LiteralPath $compositionFile | ConvertFrom-Json
    $composition.capabilities += @{id='workspace-cleanup';version='2'}
    [IO.File]::WriteAllText($compositionFile,($composition | ConvertTo-Json -Depth 8))
    foreach ($agent in 'codex','claude') {
        $package = Join-Path $fixture $agent
        Install-VoidAgentProfileAdapter -InfrastructureRoot $root -ProfilePath $profile -Adapter $agent -DestinationRoot $package | Out-Null
        $Entry = Join-Path $package 'project-binding/scripts/workspace-cleanup.ps1'
        $skill = Get-Content -Raw -LiteralPath (Join-Path $package 'void-workspace-cleanup/SKILL.md')
        Check ($skill.Contains('finish-output') -and $skill.Contains('FinalPath')) "Missing $agent release instructions."
        $installed = StartOutput "installed-$agent" @{OutputKind='publish';FinalPath=$final}
        $result = Finish $installed succeeded @{ExpectedSha256=$digest}
        Check ($result.status -ceq 'released' -and !(Test-Path $installed.path) -and (Get-FileHash $final).Hash -ceq $digest) "$agent package did not preserve the deliverable."
    }
    "PASS: $checks build and publish output assertions"
} finally {
    $target = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($target) -ne [IO.Path]::GetTempPath().TrimEnd('\','/') -or
        [IO.Path]::GetFileName($target) -cnotmatch '^vaw-build-output-[a-f0-9]{32}$') { throw 'Unsafe test directory.' }
    if ([IO.Directory]::Exists($target)) { Remove-Item -LiteralPath $target -Recurse -Force }
}
