[CmdletBinding()]
param([string]$Entry = (Join-Path $PSScriptRoot '../scripts/build-artifacts.ps1'))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'fixtures/HeldOperations.ps1')
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('vaw-build-output-' + [guid]::NewGuid().ToString('N'))
$project = Join-Path $fixture 'project'
$runs = Join-Path $project '.local/runs'
$seed = Join-Path $project 'seed.json'
$evidence = Join-Path $project 'validation.txt'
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
    $argsForItem = @{WorkRoot=$runs;ItemName=$Name;By='test';Task='build-1';Purpose='Exercise output release';SeedPath=$seed}
    foreach ($key in $Options.Keys) { $argsForItem[$key] = $Options[$key] }
    return Run new-item $argsForItem
}
function Finish($Item, $Outcome='succeeded', $Options=@{}, $ErrorLike) {
    $finishArgs = @{Path=$Item.path;OutputId=$Item.record.outputId;Outcome=$Outcome;By='test';Task='build-1';EvidencePath=$evidence;Apply=$true}
    foreach ($key in $Options.Keys) { $finishArgs[$key] = $Options[$key] }
    return Run finish-output $finishArgs $ErrorLike
}
function WritePolicy { [IO.File]::WriteAllText($policyFile,($policy | ConvertTo-Json -Depth 10)) }
function Assert-NoSweep {
    try {
        $null = & $Entry -Action sweep @common
        throw 'The retired sweep passed parameter binding.'
    } catch [System.Management.Automation.ParameterBindingException] {
        Check ($_.Exception.ParameterName -eq 'Action') 'Unexpected sweep refusal.'
    }
}
try {
    [void][IO.Directory]::CreateDirectory($runs)
    & git -C $project init -q -b main
    if ($LASTEXITCODE) { throw 'Could not initialize fixture repository.' }
    $recipe = @{contractId='void.build-seed/1';revision='fixture-v1';workingDirectory=$project;command='write compile.log'
        toolchain='PowerShell 7';validation='Verify the synthetic build output'}
    [IO.File]::WriteAllText($seed, ($recipe | ConvertTo-Json))
    [IO.File]::WriteAllText($evidence,'Synthetic checks passed.')
    $p = @{root=$project;workRoots=@('.local/runs')}
    $policy = @{schemaVersion=2;contractId='void.workspace-cleanup/2';mode='report';projects=@($p);holds=@()}
    WritePolicy
    $create = @{WorkRoot=$runs;ItemName='wrong';By='test';Task='test';Purpose='Fixture';OutputKind='build';TemporaryOnly=$true;SeedPath=$seed}
    Run new-item $create '*has not selected*' | Out-Null
    $p.releaseBuildOutputs=$true
    $policy.mode='delete'
    WritePolicy
    $before = Get-HeldFixtureSnapshot $fixture
    Run new-item $create '*delete*' | Out-Null
    Assert-NoSweep
    Check ((Get-HeldFixtureSnapshot $fixture) -ceq $before) 'Legacy delete mode created a registration or removed content.'
    $policy.mode='report'
    $p.finishOutputRoots=@('.local/runs')
    WritePolicy
    $create.Remove('SeedPath')
    Run new-item $create '*seed*' | Out-Null
    $create.SeedPath = Join-Path $project 'missing.json'
    Run new-item $create '*seed*' | Out-Null
    $create.SeedPath = Join-Path $project '.local/seed.json'
    Copy-Item -LiteralPath $seed -Destination $create.SeedPath
    Run new-item $create '*disposable*' | Out-Null
    $create.SeedPath = Join-Path $project 'malformed.json'
    [IO.File]::WriteAllText($create.SeedPath, '{')
    Run new-item $create '*seed*' | Out-Null
    foreach ($field in $recipe.Keys) {
        $invalid = $recipe.Clone()
        $invalid.Remove($field)
        [IO.File]::WriteAllText($create.SeedPath, ($invalid | ConvertTo-Json))
        Run new-item $create '*seed*' | Out-Null
        $invalid[$field] = '   '
        [IO.File]::WriteAllText($create.SeedPath, ($invalid | ConvertTo-Json))
        Run new-item $create '*seed*' | Out-Null
        $invalid[$field] = if ($field -eq 'contractId') { 'void.build-seed/2' } else { 123 }
        [IO.File]::WriteAllText($create.SeedPath, ($invalid | ConvertTo-Json))
        Run new-item $create '*seed*' | Out-Null
    }
    Check (!(Test-Path -LiteralPath (Join-Path $runs $create.ItemName))) 'An invalid seed left a work directory.'
    $create.SeedPath = $seed
    $create.OutputKind = 'publish'
    $create.Remove('TemporaryOnly')
    Run new-item $create '*FinalPath*' | Out-Null
    $create.FinalPath = Join-Path $runs 'other/app.zip'
    Run new-item $create '*outside disposable*' | Out-Null
    $legacy = Run new-item @{WorkRoot=$runs;ItemName='ordinary';By='test';Task='ordinary';Purpose='Ordinary output'}
    Run finish-output @{Path=$legacy.path;OutputId=$legacy.record.artifactId;Outcome='succeeded';By='test';Task='ordinary'
        EvidencePath=$evidence;Apply=$true} '*record or directory identity mismatch*' | Out-Null

    $a = StartOutput build @{OutputKind='build';TemporaryOnly=$true}
    $archive = $a.record.seed.snapshot
    $saved = Get-Content -LiteralPath $archive -Raw | ConvertFrom-Json
    $snapshotDigest = (Get-FileHash -LiteralPath $archive).Hash
    Check ($saved.contractId -ceq 'void.build-artifacts/1' -and $saved.id -ceq $a.record.outputId -and
        $saved.source -ieq $seed -and $saved.sha256 -ieq (Get-FileHash -LiteralPath $seed).Hash -and
        $a.record.seed.snapshotSha256 -ieq $snapshotDigest) 'Missing durable recipe or incorrect seed binding.'
    foreach ($field in $recipe.Keys) { Check ($saved.recipe.$field -ceq $recipe[$field]) "Snapshot changed $field." }
    Set-Content -LiteralPath (Join-Path $a.path 'compile.log') 'compiler diagnostics'
    $movedPath = Join-Path $runs 'renamed-build'
    [IO.Directory]::Move($a.path,$movedPath)
    Run finish-output @{Path=$movedPath;OutputId=$a.record.outputId;Outcome='succeeded'} '*mismatch*' | Out-Null
    [IO.Directory]::Move($movedPath,$a.path)
    $wrong = @{Path=$a.path;OutputId=('0'*32);Outcome='succeeded'}
    Run finish-output $wrong '*mismatch*' | Out-Null
    foreach ($outcome in 'failed','cancelled') {
        $failed = StartOutput $outcome @{OutputKind='build';TemporaryOnly=$true}
        Check ((Finish $failed $outcome).status -ceq 'retained' -and (Test-Path $failed.path)) "$outcome lost evidence."
        Check ((Finish $failed).status -ceq 'held' -and (Test-Path $failed.path)) "A later success overwrote $outcome."
    }
    $u = Run use @{Path=$a.path;By='another';Task='verification';Purpose='Read the result'}
    Check ((Finish $a).status -ceq 'held' -and (Test-Path $a.path)) 'Declared consumer lost output.'
    Run release @{Path=$a.path;UseId=$u.useId} | Out-Null
    $p.releaseBuildOutputs=$false
    WritePolicy
    Finish $a succeeded @{} '*outside a project work root selected*' | Out-Null
    $p.releaseBuildOutputs=$true
    $policy.mode='delete'
    WritePolicy
    $before = Get-HeldFixtureSnapshot $fixture
    $obsolete = Run finish-output @{Path=$a.path;OutputId=$a.record.outputId;By='test';Task='build-1';Outcome='succeeded';EvidencePath=$evidence}
    Check ($obsolete.status -ceq 'report_only' -and !$obsolete.authorized -and !$obsolete.eligible) 'Implicit legacy deletion was still authorized.'
    Finish $a succeeded @{} '*authority*' | Out-Null
    Check ((Get-HeldFixtureSnapshot $fixture) -ceq $before) 'A delete-mode policy replaced the explicit root grant.'
    $policy.mode='report'
    WritePolicy
    # Recreate the old automatic-delete combination. Even a later root grant cannot enroll this output.
    $historical = StartOutput historical @{OutputKind='build';TemporaryOnly=$true}
    $historical.record.PSObject.Properties.Remove('seed')
    $historical.record.PSObject.Properties.Remove('artifactContract')
    $historical.record.finishAuthority = 'legacy'
    [IO.File]::WriteAllText((Join-Path $historical.path 'vaw-item.json'), ($historical.record | ConvertTo-Json -Depth 10))
    $p.Remove('finishOutputRoots')
    $policy.mode='delete'
    WritePolicy
    $before = Get-HeldFixtureSnapshot $fixture
    Run finish-output @{Path=$historical.path;OutputId=$historical.record.outputId;Outcome='succeeded'} '*seed*' | Out-Null
    Check ((Get-HeldFixtureSnapshot $fixture) -ceq $before) 'Historical auto-delete consumed an output.'
    $policy.mode='report'
    $p.finishOutputRoots=@('.local/runs')
    WritePolicy
    Finish $historical succeeded @{} '*seed*' | Out-Null
    Check (Test-Path -LiteralPath $historical.path) 'A new grant enrolled historical output.'
    $policy.holds=@(@{path=$a.path;reason='Inspect it';date='2026-11-26'})
    WritePolicy
    Check ((Finish $a).status -ceq 'held' -and (Test-Path $a.path)) 'Owner hold was ignored.'
    $policy.holds=@()
    WritePolicy
    $result = Finish $a
    Check ($result.status -ceq 'released' -and !(Test-Path $a.path) -and (Test-Path $legacy.path)) 'Wrong release scope.'
    Check ((Get-FileHash -LiteralPath $archive).Hash -ceq $snapshotDigest) 'Release changed the archived seed.'
    $receipt = Get-Content -Raw -LiteralPath $result.receipt | ConvertFrom-Json
    Check ($receipt.contractId -ceq 'void.build-artifacts/1' -and $receipt.seed.snapshotSha256 -ieq $snapshotDigest) 'Incorrect receipt contract or seed.'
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
    $unverified = Finish $rerun
    Check ($unverified.status -ceq 'held' -and 'expected_digest_required' -cin $unverified.reasons) 'Existing delivery lacked a pinned digest.'
    Check ((Finish $rerun succeeded @{ExpectedSha256=$digest}).status -ceq 'released') 'Matching existing package was not accepted.'

    # The primary checkout holds source throughout. Both .NET operations use their own intermediates.
    $csproj = Join-Path $project 'Demo.csproj'
    $sdk = (& dotnet --version) -split '\.'
    if ($LASTEXITCODE) { throw 'A .NET SDK is required for the build/publish fixture.' }
    [IO.File]::WriteAllText($csproj,('<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net' + $sdk[0] + '.0</TargetFramework><OutputType>Exe</OutputType><EnableDefaultCompileItems>false</EnableDefaultCompileItems></PropertyGroup><ItemGroup><Compile Include="Program.cs"/></ItemGroup></Project>'))
    [IO.File]::WriteAllText((Join-Path $project 'Program.cs'),'System.Console.WriteLine("retained package works");')
    $interrupted = StartOutput interrupted @{OutputKind='publish';FinalPath=$final}
    $locked = [IO.File]::Open((Join-Path $interrupted.path 'locked.bin'),'CreateNew','Write','Read')
    try { $prepared = Finish $interrupted succeeded @{ExpectedSha256=$digest} }
    finally { $locked.Dispose() }
    Check ($prepared.status -ceq 'held' -and (Test-Path -LiteralPath $prepared.receipt)) 'Expected a verification receipt before interruption.'
    # Simulate interruption after the record was removed but before the final directory unlink.
    Remove-Item -LiteralPath (Join-Path $interrupted.path 'vaw-item.json')
    $priorState = Get-HeldFixtureSnapshot $fixture
    $plan = Run plan @{}
    $pending = @($plan.items | Where-Object path -EQ $interrupted.path)
    Check ($pending.Count -eq 1 -and 'unfinished_deletion' -cin $pending[0].reasons) 'The plan lost the interrupted output.'
    Assert-NoSweep
    Check ((Get-HeldFixtureSnapshot $fixture) -ceq $priorState) 'Reporting or a refused sweep changed pending recovery.'
    Check ((Finish $interrupted succeeded @{ExpectedSha256=$digest}).status -ceq 'released' -and (Get-FileHash $final).Hash -ceq $digest) 'Scoped recovery lost the package.'
    $demoSeed = $recipe.Clone()
    $demoSeed.toolchain = ".NET SDK $($sdk -join '.')"
    $demoSeed.command = 'dotnet build Demo.csproj -c Debug --artifacts-path .local/runs/compile/artifacts --nologo'
    $demoSeed.validation = 'The compiler returns exit code zero.'
    $buildRecipe = Join-Path $project 'compile.json'
    [IO.File]::WriteAllText($buildRecipe, ($demoSeed | ConvertTo-Json))
    $compiled = StartOutput compile @{OutputKind='build';TemporaryOnly=$true;SeedPath=$buildRecipe}
    & dotnet build $csproj -c Debug --artifacts-path (Join-Path $compiled.path 'artifacts') --nologo | Out-Host
    if ($LASTEXITCODE) { throw 'Fixture build failed.' }
    $compileProof = Join-Path $project 'compile.txt'
    [IO.File]::WriteAllText($compileProof,'Demo build passed with exit code zero.')
    Check ((Finish $compiled succeeded @{EvidencePath=$compileProof}).status -ceq 'released' -and !(Test-Path $compiled.path)) 'Actual build scratch survived.'
    $publishDir = Join-Path $project 'packages/demo-v1'
    $demoSeed.command = 'dotnet publish Demo.csproj -c Release --artifacts-path .local/runs/publish/artifacts -o packages/demo-v1 --nologo'
    $demoSeed.validation = 'Publish succeeds and the entire output directory matches its SHA-256 digest.'
    $publishRecipe = Join-Path $project 'publish.json'
    [IO.File]::WriteAllText($publishRecipe, ($demoSeed | ConvertTo-Json))
    $published = StartOutput publish @{OutputKind='publish';FinalPath=$publishDir;SeedPath=$publishRecipe}
    & dotnet publish $csproj -c Release --artifacts-path (Join-Path $published.path 'artifacts') -o $publishDir --nologo | Out-Host
    if ($LASTEXITCODE) { throw 'Fixture publish failed.' }
    $before = Run package-info @{Path=$publishDir}
    $publishProof = Join-Path $project 'publish.txt'
    [IO.File]::WriteAllText($publishProof, "Demo publish passed. Package digest $($before.sha256)")
    $verified = @{ExpectedSha256=$before.sha256;EvidencePath=$publishProof}
    $use = Run use @{Path=$published.path;By='reader';Task='package-review';Purpose='Inspect intermediates'}
    Check ((Finish $published succeeded $verified).status -ceq 'held') 'Could not defer verified publish.'
    Run release @{Path=$published.path;UseId=$use.useId} | Out-Null
    $unexpected = Join-Path $publishDir 'unexpected.txt'
    Set-Content $unexpected 'changed package'
    Finish $published succeeded $verified '*does not match*' | Out-Null
    Remove-Item -LiteralPath $unexpected
    $closed = Finish $published succeeded $verified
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
    $composition.capabilities += @{id='build-artifacts';version='1'}
    [IO.File]::WriteAllText($compositionFile,($composition | ConvertTo-Json -Depth 8))
    foreach ($agent in 'codex','claude') {
        $package = Join-Path $fixture $agent
        Install-VoidAgentProfileAdapter -InfrastructureRoot $root -ProfilePath $profile -Adapter $agent -DestinationRoot $package | Out-Null
        $Entry = Join-Path $package 'project-binding/scripts/build-artifacts.ps1'
        $skill = Get-Content -Raw -LiteralPath (Join-Path $package 'void-build-artifacts/SKILL.md')
        Check ($skill.Contains('finish-output') -and $skill.Contains('FinalPath') -and $skill.Contains('SeedPath') -and
            $skill.Contains('Apply') -and !(Test-Path -LiteralPath (Join-Path $package 'void-workspace-cleanup'))) "Incorrect $agent release instructions."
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
