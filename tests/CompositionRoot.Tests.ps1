#Requires -Version 7.5
# Offline rehearsal of an independent root clone. All Git data, working
# directories, payloads and commits belong exclusively to this run.
[CmdletBinding()]
param([switch]$WithTools)
if (!$IsWindows) { return 'SKIP: composition directory leases require Windows.' }
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$runtime = Split-Path -Parent $PSScriptRoot
$command = Join-Path $runtime 'scripts/workspace-composition.ps1'
. (Join-Path $runtime 'scripts/composition/Bootstrap.ps1')
foreach ($part in 'Transaction','Definition','Authority','FreshSources') {
    . (Join-Path $runtime "src/VoidAgent.Composition/$part.ps1")
}
$checks = 0
function Assert-Result([bool]$Condition, [string]$Why) {
    if (!$Condition) { throw $Why }
    $script:checks++
}
function Assert-Denied([scriptblock]$Call,[string]$Reason) {
    try { $null = & $Call }
    catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        $script:checks++
        return
    }
    throw "Missing expected refusal matching '$Reason'."
}
function Invoke-TestGit([string]$Path,[string[]]$Arguments) {
    & git --no-optional-locks -c user.name=Fixture -c user.email=fixture@example.invalid -c core.hooksPath=NUL -c core.autocrlf=false -c commit.gpgSign=false -C $Path @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git $($Arguments[0]) failed." }
}
function New-TestRepo([string]$Path) {
    [VoidAgent.CompositionLease]::CreateDirectory($Path)
    Invoke-TestGit $Path @('init','-q','-b','main','--template=')
}
function Save-TestCommit([string]$Path, [string]$Message) {
    Invoke-TestGit $Path @('add','--','.')
    Invoke-TestGit $Path @('commit','-qm',$Message)
    Invoke-TestGit $Path @('rev-parse','HEAD')
}
$fixture = [IO.Directory]::CreateTempSubdirectory('vaw-root-').FullName
$base = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$original = [VoidAgent.CompositionLease]::Open($fixture,$true,0)
$id = $original.Id
$original.Dispose()
try {
    $legacy = Join-Path $fixture 'definition'
    $root = Join-Path $fixture 'Example'
    $demo = Join-Path $fixture 'demo'
    $member = Join-Path $root 'Member'
    New-TestRepo $demo
    [IO.File]::WriteAllText("$demo\Example.csproj",'<Project Sdk="Microsoft.NET.Sdk"/>')
    $pin = Save-TestCommit $demo 'Synthetic member'
    New-TestRepo $legacy
    [VoidAgent.CompositionLease]::CreateDirectory("$legacy\recipes")
    [IO.File]::WriteAllText("$legacy\.gitattributes",'* -text')
    [IO.File]::WriteAllText("$legacy\README.md",'Synthetic workspace')
    $workplace = '{"schemaVersion":1,"displayName":"Example","id":"example","governance":{"authority":{}},"revision":"1","platformVersion":"1.0.0.0","profileRevision":"1","members":[{"profileId":"member","remoteName":"origin"}]}'
    $recipe = '{"schemaVersion":1,"name":"Example","configurations":["Debug","Release"],"requiredFiles":[],"managed":[{"member":"member","folder":"Example","source":"Example.csproj"}],"native":[]}'
    [IO.File]::WriteAllText("$legacy\workplace.json",$workplace)
    [IO.File]::WriteAllText("$legacy\recipes\solution.json",$recipe)
    $url = 'https://example.invalid/team/member.git'
    $definition = [ordered]@{
        schemaVersion=1; workplaceSha256=(Get-CompositionDigest ([Text.Encoding]::UTF8.GetBytes($workplace)))
        recipeSha256=(Get-CompositionDigest ([Text.Encoding]::UTF8.GetBytes($recipe)))
        sources=@(@{id='member';folder='Member';repository=$url;commit=$pin})
        dependencies=@();packages=@()
    }
    [IO.File]::WriteAllText("$legacy\composition.json",($definition | ConvertTo-Json -Depth 12))
    $old = Save-TestCommit $legacy 'Legacy layout'
    $files = New-CompositionRootFiles -DefinitionRoot $legacy -Revision $old
    foreach ($name in $files.Keys) { [IO.File]::WriteAllBytes((Join-Path $legacy $name),$files[$name]) }
    $revision = Save-TestCommit $legacy 'Reviewed root'
    Invoke-TestGit $fixture @('clone','-q','--no-local',$legacy,$root)
    $entry = Join-Path $root 'Bootstrap.ps1'
    $inspection = & $entry
    Assert-Result ($inspection.Revision -ceq $revision -and $inspection.State -ceq 'missing_sources' -and
        $inspection.Missing.Count -eq 1 -and $inspection.Pins[0].commit -ceq $pin) 'Expected an offline acquisition preview.'
    Assert-Denied { & $entry -Action acquire -Revision $revision } 'budget'
    Assert-Denied { & $entry -Action acquire -Revision $revision -SourceBytes 1 } 'budget'
    Assert-Denied { & $command -Root $root -Action inspect -Revision $old } 'reviewed composition revision'
    [VoidAgent.CompositionLease]::CreateDirectory($member)
    Assert-Denied { & $entry } 'path|could not find|not find|Git checkout'
    [IO.Directory]::Delete($member)
    # Replace only the HTTPS exchange with a local Git upload-pack. Exercise
    # real initialization, byte checks, detached checkout, retry and admission.
    $reviewed = Read-CompositionDefinition $root $revision
    $stageGit = (Get-Command Invoke-CompositionStageGit).ScriptBlock
    $exchange = @{ Attempts = 0 }
    & {
        function Invoke-CompositionStageGit {
            param([string]$Stage, [string[]]$Arguments, [long]$Limit, [switch]$Network)
            if ($Arguments[0] -ne 'fetch') { return & $stageGit $Stage $Arguments $Limit -Network:$Network }
            if (!$Network -or $Arguments[-1] -ne $pin -or $Arguments[-2] -cne 'origin') {
                throw 'Wrong acquisition request.'
            }
            $exchange.Attempts++
            if ($exchange.Attempts -eq 1) { throw 'Unavailable synthetic source commit.' }
            $Arguments[-2] = $demo
            Invoke-TestGit $Stage $Arguments
        }
        $params = @{ Root=$root; Definition=$reviewed.Definition; Revision=$revision; RequireClean=$true; Acquire=$true; MaxBytes=4MB }
        Assert-Denied { Get-CompositionSources @params } 'Unavailable synthetic source'
        Assert-Result (!(Test-Path -LiteralPath $member)) 'Failed fetch adopted a partial checkout.'
        $retry = @(Get-CompositionSources @params)
        Assert-Result ($retry.Count -eq 1 -and $retry[0].Commit -ceq $pin -and $exchange.Attempts -eq 2) 'Missing source retry failed.'
    }
    Invoke-TestGit $member @('remote','set-url','origin','https://example.invalid/team/wrong.git')
    Assert-Denied { & $entry } 'matching HTTPS origin'
    Invoke-TestGit $member @('remote','set-url','origin',$url)
    $installed = & $command -Root $root -Action inspect -Revision $revision
    Assert-Result ($installed.Members[0].Commit -ceq $pin -and $installed.State -ceq 'inspected') 'Unexpected member pin.'
    $second = & $entry -Action acquire -Revision $revision -SourceBytes 1MB
    Assert-Result ($second.Members[0].Commit -ceq $pin) 'Existing checkout must be reused offline.'
    foreach ($path in '.governance/state/activation.json','.local/cache','Member','SDKs/manifest.json','Integration/Example.slnx','recipes/extra.json') {
        Invoke-TestGit $root @('check-ignore','-q','--',$path)
        $checks++
    }
    [IO.File]::WriteAllText("$root\hidden.txt",'fixture')
    Invoke-TestGit $root @('add','-f','--','hidden.txt')
    Assert-Denied { & $entry } 'index'
    Invoke-TestGit $root @('restore','--staged','--','hidden.txt')
    [IO.File]::WriteAllText("$member\new.txt",'fixture')
    Assert-Denied { & $entry } 'clean checkout'
    [IO.File]::Delete("$member\new.txt")
    $marker = Join-Path $root '.governance/state/root-migration'
    $null = [IO.Directory]::CreateDirectory($marker)
    [IO.File]::WriteAllText("$marker\pending.json",'{}')
    Assert-Denied { & $command -Action restore -Root $root -OperationId ([guid]::NewGuid().ToString('D')) } 'pending workspace root migration'
    Assert-Denied { & $entry -Action acquire -Revision $revision -SourceBytes 1MB } 'private installation'
    [IO.File]::Delete("$marker\pending.json")
    [IO.Directory]::Delete($marker)
    if ($WithTools) {
        $plan = & $entry -Action preview -Revision $revision
        $known = & $command -Root $root -Action preview -Revision $revision
        Assert-Result ($plan.State -eq 'planned' -and $plan.Solution -ceq $known.Solution -and $plan.Bytes -eq $known.Bytes) 'Bootstrap and runtime disagree.'
        Assert-Denied { & $entry -Action prepare -Revision $revision -PlanId ('0'*64) } 'stale PlanId'
        $applied = & $entry -Action prepare -Revision $revision -PlanId $plan.PlanId
        Assert-Result ($applied.State -eq 'committed' -and (Test-Path -LiteralPath $applied.Solution)) 'Missing generated solution.'
        $verified = & $command -Root $root -Action verify -Revision $revision
        Assert-Result ($verified.State -eq 'unchanged' -and $verified.Projects -eq 1) 'Repeat preparation must be idempotent.'
        $undo = & $entry -Action restore -OperationId $applied.OperationId
        Assert-Result ($undo.State -eq 'rolled_back' -and !(Test-Path -LiteralPath $applied.Solution)) 'Generated output was not restored.'
        $again = & $command -Root $root -Action restore -OperationId $applied.OperationId
        Assert-Result ($again.Changed.Count -eq 0) 'Repeated restore changed the layout.'
    }
    Assert-Result (!@(Invoke-TestGit $root @('status','--short')).Count) 'Root is dirty after the rehearsal.'

    # Upgrade the original synthetic repository independently of the clone.
    # Exercise both names used by new packs and existing Windows workspaces.
    . "$runtime/scripts/composition/RootHistory.ps1"
    . "$runtime/src/VoidAgent.Workplace/Root.ps1"
    $script:pathComparison = [StringComparison]::OrdinalIgnoreCase
    $plainReader = '737bda3dec8a452ca74b46917f6a904808523a5c'
    $documentReader = '55b999c520685790df96b2e798fc2e585c0a0a28'
    $licenseReader = '978b60318582ac34d68bd9d57ab38dc9cbb4097f'
    $combinedReader = '72d625c2f90d123092bbb42892cabece1dc97727'
    Assert-Result ((Test-CompositionLegacyBootstrap $plainReader) -and
        !(Test-CompositionLegacyBootstrap $plainReader -WithLicense)) 'Original reader accepted the licensed layout.'
    Assert-Result ((Test-CompositionLegacyBootstrap $documentReader 'Docs') -and
        !(Test-CompositionLegacyBootstrap $documentReader 'Docs' -WithLicense)) 'Document reader accepted a license.'
    Assert-Result ((Test-CompositionLegacyBootstrap $licenseReader -WithLicense) -and
        !(Test-CompositionLegacyBootstrap $licenseReader 'Docs' -WithLicense)) 'License reader accepted a document pack.'
    Assert-Result ((Test-CompositionLegacyBootstrap $combinedReader 'Docs' -WithLicense) -and
        !(Test-CompositionLegacyBootstrap $combinedReader 'Docs')) 'Combined reader must require a license.'
    Assert-Result (!(Test-CompositionLegacyBootstrap ('0' * 40) 'Docs' -WithLicense)) 'Unknown reader accepted.'
    [IO.File]::WriteAllText("$legacy/LICENSE",'Synthetic license')
    [IO.File]::WriteAllText("$legacy/.gitignore",(Get-CompositionIgnoreText -WithLicense))
    $licensedTip = Save-TestCommit $legacy 'Add a root license'
    $inspection = & "$legacy/Bootstrap.ps1" -Revision $licensedTip
    $audit = Get-RootHistory $legacy -Audit
    Assert-Result ($inspection.Files.Count -eq 8 -and $inspection.Files['LICENSE'] -and
        $inspection.Files['LICENSE'] -ceq $audit.Definition.Files['LICENSE']) 'Missing license in bootstrap or audited archive.'

    # A valid tip must not mask the same ignore policy used with a different tree.
    $invalid = Join-Path $fixture 'invalid-policy'
    Invoke-TestGit $fixture @('clone','-q','--no-local',$legacy,$invalid)
    [IO.File]::WriteAllText("$invalid/.gitignore",(Get-CompositionIgnoreText))
    $mismatch = Save-TestCommit $invalid 'Omit the exception for the tracked license'
    Assert-Denied { Read-CompositionDefinition $invalid $mismatch } 'ignore policy'
    [IO.File]::Delete("$invalid/LICENSE")
    $null = Save-TestCommit $invalid 'Restore the unlicensed layout'
    Assert-Denied { Get-RootHistory $invalid -Audit } 'ignore policy'

    foreach ($pair in @(@($legacy,'Docs'),@($root,'docs'))) {
        $target,$folder = $pair
        $withLicense = $target -eq $legacy
        $expectedCount = if ($withLicense) { 17 } else { 16 }
        $null = [IO.Directory]::CreateDirectory("$target/$folder")
        $argsPack = @{RepositoryPath=$target; Scope='workspace'; IncludeHistory=$true; ConfigPath="$folder/tracking.json"}
        $null = & "$runtime/scripts/documentation-pack.ps1" @argsPack -Apply
        $config = Join-Path $target "$folder/tracking.json"
        $choice = Read-CompositionJson ([IO.File]::ReadAllText($config))
        $choice.scopeId = 'example'
        $choice.requiredDocuments = @('README.md')
        $content = $choice | ConvertTo-Json -Depth 8
        [IO.File]::WriteAllText($config,$content)
        [IO.File]::WriteAllText("$target/.gitignore",(Get-CompositionIgnoreText $folder -WithLicense:$withLicense))
        [IO.File]::WriteAllText("$target/$folder/unselected.md",'local notes')
        $tip = Save-TestCommit $target 'Select workspace records'
        $inspection = & "$target/Bootstrap.ps1" -Revision $tip
        Assert-Result ($inspection.Files.Count -eq $expectedCount -and $inspection.Pins.Count -eq 1) 'Unexpected documented clone.'
        $null = Assert-VoidAgentWorkspaceRoot $target
        Assert-Result ((Read-CompositionDefinition $target $tip).Files.Count -eq $expectedCount) 'Root reader lost the pack.'
        Invoke-TestGit $target @('check-ignore','-q','--',"$folder/unselected.md")
        if ($target -eq $root) { Assert-Denied { Get-RootHistory $target } 'Unreviewed reference' }
        Assert-Result ((Get-RootHistory $target -Audit).Head -ceq $tip) 'Incomplete history review.'
        Assert-Denied { Assert-CompositionTracking ($content.Replace('example','other')) $folder 'example' } 'owner'
        foreach ($fake in '"example"','"README.md"','"roadmap"') {
            Assert-Denied { Assert-CompositionTracking ($content.Replace($fake,'true')) $folder 'example' } 'owner|kind'
        }
        Assert-Denied { Assert-CompositionPublicText 'Review .governance\databases\private' } 'private state'
        Assert-Denied { Assert-CompositionTracking ($content.Replace('TODO.md','Extra.md')) $folder 'example' } 'tracking path'
        Invoke-TestGit $target @('add','-f','--',"$folder/unselected.md")
        Assert-Denied { Read-CompositionDefinition $target $tip } 'index'
        Invoke-TestGit $target @('restore','--staged','--',"$folder/unselected.md")
        $notes = Join-Path $target "$folder/FINDINGS.md"
        [IO.File]::AppendAllText($notes,' /home/sample/private')
        $privateTip = Save-TestCommit $target 'Synthetic rejected content'
        Assert-Denied { Read-CompositionDefinition $target $privateTip } 'private state'
        Assert-Denied { Assert-VoidAgentWorkspaceRoot $target } 'private state'
        Invoke-TestGit $target @('restore',"--source=$tip",'--',"$folder/FINDINGS.md")
        $null = Save-TestCommit $target 'Restore clean content'
        Assert-Denied { Get-RootHistory $target -Audit } 'private state'
    }
    [pscustomobject]@{ Assertions=$checks; WithTools=[bool]$WithTools; BootstrapBytes=$files['Bootstrap.ps1'].Length }
} finally {
    $path = (Resolve-Path -LiteralPath $fixture).Path
    $check = [VoidAgent.CompositionLease]::Open($path,$true,0)
    try {
        if ($check.Id -cne $id -or [IO.Path]::GetDirectoryName($path) -ine $base -or
            [IO.Path]::GetFileName($path) -cnotlike 'vaw-root-*') { throw 'Fixture identity changed.' }
    } finally { $check.Dispose() }
    Remove-Item -LiteralPath $path -Recurse -Force
}
