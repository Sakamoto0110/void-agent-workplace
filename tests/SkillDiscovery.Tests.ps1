$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1') -Force
Import-Module (Join-Path $root 'src/VoidAgent.Contracts/VoidAgent.Contracts.psm1') -Force
$script:assertions = 0
function Assert-True([bool]$Value, [string]$Message) {
    $script:assertions++
    if (-not $Value) { throw $Message }
}
function Invoke-Catalog([string]$Entry, [string[]]$Arguments, [int]$ExpectedExit = 0) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $Entry @Arguments)
    Assert-True ($LASTEXITCODE -eq $ExpectedExit) "Unexpected exit $LASTEXITCODE from '$Entry': $($output -join ' ')"
    ($output -join "`n") | ConvertFrom-Json
}
function Assert-Rejected([scriptblock]$Action, [string]$ExpectedMessage) {
    $message = $null
    try { & $Action | Out-Null } catch { $message = $_.Exception.Message }
    Assert-True ($null -ne $message -and $message -like $ExpectedMessage) "Expected rejection '$ExpectedMessage', got '$message'."
}

# Execute the entry skill's documented locator from an unrelated working directory.
# This catches instructions that work only after packaging or assume the project is cwd.
function Get-BootstrapCommands([string]$SkillPath) {
    $instructions = [IO.File]::ReadAllText($SkillPath)
    $block = [regex]::Match($instructions, '(?s)```powershell\r?\n(?<commands>.*?)\r?\n```')
    Assert-True $block.Success 'project-binding must expose runnable source/installed path discovery.'
    $skillDirectory = Split-Path -Parent $SkillPath
    . ([scriptblock]::Create($block.Groups['commands'].Value))
    [pscustomobject]@{ Resolver = $resolver; Catalog = $catalog }
}

$tempBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempBase ('VoidAgentWorkplace-discovery-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($tempBase + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($testRoot)).StartsWith('VoidAgentWorkplace-discovery-', [StringComparison]::Ordinal)) {
    throw 'Unsafe discovery test directory.'
}
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    $profiles = Join-Path $testRoot 'profiles'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles') -Destination $profiles -Recurse
    # A small project selects only binding/discovery and its own review skill.
    $compositionPath = Join-Path $profiles 'sample/composition.json'
    $composition = Get-Content -Raw -LiteralPath $compositionPath | ConvertFrom-Json
    $composition.capabilities = @($composition.capabilities | Where-Object { $_.id -in @('project-binding', 'skill-discovery') })
    $composition | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $compositionPath -Encoding utf8NoBOM
    $repository = Join-Path $testRoot 'repository'
    New-Item -ItemType Directory -Path $repository | Out-Null
    & git -C $repository init --initial-branch=main | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the synthetic repository.' }
    & git -C $repository remote add origin 'https://example.test/acme/sample.git'
    if ($LASTEXITCODE -ne 0) { throw 'Could not configure the synthetic remote.' }
    $projectFile = Join-Path $repository 'PROJECT.md'
    Set-Content -LiteralPath $projectFile -Value '# Synthetic project' -Encoding utf8NoBOM
    $bindings = Join-Path $testRoot 'bindings.json'
    Register-VoidAgentBinding -RepositoryPath $repository -RemoteName origin -ProfileId sample `
        -ProfileRevision 1 -BindingsPath $bindings -ProfilesPath $profiles | Out-Null
    $bindingHash = (Get-FileHash -LiteralPath $bindings).Hash
    $projectHash = (Get-FileHash -LiteralPath $projectFile).Hash
    $gitBefore = @(& git -C $repository status --porcelain=v1 --untracked-files=all) -join "`n"
    $sourceEntry = Join-Path $root 'vaw.ps1'
    $common = @('-RepositoryPath', $repository, '-BindingsPath', $bindings, '-Json')

    foreach ($agent in @('codex', 'claude')) {
        $sourceSkill = Join-Path $profiles "sample/adapters/$agent/skills/sample-review/SKILL.md"
        $authored = [IO.File]::ReadAllText($sourceSkill)
        $authored = [regex]::Replace($authored, '(?m)^description:.*$', "description: >-`n  Review the synthetic sample`n  without changing project files.")
        [IO.File]::WriteAllText($sourceSkill, $authored)
        $sourceArgs = $common + @('-Agent', $agent, '-ProfilesPath', $profiles)
        $compositionText = [IO.File]::ReadAllText($compositionPath)
        try {
            $duplicate = $compositionText | ConvertFrom-Json
            $duplicate.capabilities += $duplicate.capabilities[0]
            $duplicate | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $compositionPath -Encoding utf8NoBOM
            $rejected = Invoke-Catalog $sourceEntry (@('skills', 'list') + $sourceArgs) 1
            Assert-True ($rejected.message -like '*duplicate capability*') 'Discovery accepted ambiguous duplicate selections.'
        }
        finally { [IO.File]::WriteAllText($compositionPath, $compositionText) }
        $catalog = Invoke-Catalog $sourceEntry (@('skills', 'list') + $sourceArgs)
        Assert-True ($catalog.complete -and $catalog.diagnostics.Count -eq 0) 'A healthy catalog must be complete.'
        Assert-True ($catalog.skills.Count -eq 2) 'Catalog must follow the small composition, not all global capabilities.'
        Assert-True (($catalog.skills.name -join ',') -ceq 'project-binding,sample-review') 'Available skill selection differs.'
        $bootstrap = Invoke-Catalog $sourceEntry (@('skills', 'show', 'project-binding') + $sourceArgs)
        Push-Location $testRoot
        try {
            $commands = Get-BootstrapCommands $bootstrap.skills[0].path
            $resolved = Invoke-Catalog $commands.Resolver @('-RepositoryPath', $repository, '-BindingsPath', $bindings,
                '-ProfilesPath', $profiles, '-CompatibilityScope', 'Common')
            Assert-True ($resolved.status -ceq 'bound_scoped' -and $resolved.compatibility.scope -ceq 'common') 'Documented source resolver did not bootstrap.'
            $discovered = Invoke-Catalog $commands.Catalog (@('skills', 'list') + $sourceArgs)
            Assert-True ($discovered.agent -ceq $agent -and $discovered.complete) 'Documented source catalog did not load the selected agent.'
        }
        finally { Pop-Location }
        Assert-True ($catalog.skills[1].description -ceq 'Review the synthetic sample without changing project files.') 'A folded description did not remain useful for discovery.'
        Assert-True (@($catalog.skills | Where-Object { $_.PSObject.Properties.Name -contains 'content' }).Count -eq 0) 'List exposed instruction bodies.'
        Assert-True (@($catalog.skills | Where-Object { $_.PSObject.Properties.Name -contains 'contracts' }).Count -eq 0) 'List exposed dependency details.'
        $shown = Invoke-Catalog $sourceEntry (@('skills', 'show', 'sample-review') + $sourceArgs)
        Assert-True ($shown.skills.Count -eq 1 -and $shown.skills[0].content -ceq [IO.File]::ReadAllText($sourceSkill)) 'Show must return only the exact requested skill.'
        Assert-True (($shown.skills[0].contracts.id -join ',') -ceq 'sample.review-output/1,void.multi-agent-record/1') 'Required handoff contracts were not resolved.'
        foreach ($contract in $shown.skills[0].contracts) {
            Assert-True (Test-Path -LiteralPath $contract.path -PathType Leaf) 'A declared contract path is unusable.'
            Assert-True ($contract.read -and $contract.write) 'Contract access declarations were lost.'
        }
        $unknown = Invoke-Catalog $sourceEntry (@('skills', 'show', 'void-workflow') + $sourceArgs) 1
        Assert-True ($unknown.message -like '*not available*') 'An unavailable skill was silently substituted.'

        try {
            [IO.File]::WriteAllText($sourceSkill, "---`nname: sample-review`n---`nBroken header fixture.")
            $partial = Invoke-Catalog $sourceEntry (@('skills', 'list') + $sourceArgs)
            Assert-True (-not $partial.complete -and $partial.skills.Count -eq 1 -and $partial.skills[0].name -ceq 'project-binding') 'Malformed optional header hid a usable catalog entry.'
            Assert-True ($partial.diagnostics.Count -eq 1 -and $partial.diagnostics[0].code -ceq 'skill_unavailable' -and $partial.diagnostics[0].name -ceq 'sample-review') 'Partial catalog did not identify its unavailable entry.'
            $broken = Invoke-Catalog $sourceEntry (@('skills', 'show', 'sample-review') + $sourceArgs) 1
            Assert-True ($broken.message -like '*description*') 'Explicit lookup concealed a malformed requested header.'
            $textArgs = @('skills', 'list') + @($sourceArgs | Where-Object { $_ -cne '-Json' })
            $textOutput = @(& pwsh -NoProfile -NonInteractive -File $sourceEntry @textArgs) -join "`n"
            Assert-True ($LASTEXITCODE -eq 0 -and $textOutput -like '*incomplete*' -and $textOutput -like '*skill_unavailable*') 'Text catalog concealed a partial result.'
        }
        finally { [IO.File]::WriteAllText($sourceSkill, $authored) }

        $destination = Join-Path $testRoot $agent
        $activation = Invoke-Catalog (Join-Path $root 'scripts/install-profile-adapter.ps1') @(
            '-RepositoryPath', $repository, '-ProfilesPath', $profiles, '-BindingsPath', $bindings,
            '-Adapter', $agent, '-DestinationRoot', $destination)
        $entry = Join-Path $destination 'project-binding/vaw.ps1'
        $contract = [IO.File]::ReadAllText($activation.activationContractPath)
        Assert-True ($contract.Contains($root) -and $contract.Contains($entry) -and $contract.Contains($bindings)) 'The generated contract did not record the absolute activation paths.'
        $installedSkill = [IO.File]::ReadAllText((Join-Path $activation.commandRoot 'SKILL.md'))
        Assert-True ($installedSkill.Contains($activation.commandRoot) -and $installedSkill.Contains($activation.activationContractPath)) 'The installed project-binding skill did not record its absolute bootstrap paths.'
        $installed = Invoke-Catalog $entry @('skills', 'list', '-RepositoryPath', $repository, '-Json')
        Assert-True ($installed.agent -ceq $agent -and $installed.skills.Count -eq 2) 'Installed catalog did not infer its agent.'
        Push-Location $testRoot
        try {
            $commands = Get-BootstrapCommands (Join-Path $destination 'project-binding/SKILL.md')
            $resolved = Invoke-Catalog $commands.Resolver @('-RepositoryPath', $repository, '-CompatibilityScope', 'Common')
            Assert-True ($resolved.status -ceq 'bound_scoped' -and $resolved.compatibility.scope -ceq 'common') 'The installed resolver did not use its recorded binding registry.'
            $otherRegistry = Join-Path $testRoot 'missing-bindings.json'
            $override = Invoke-Catalog $commands.Resolver @('-RepositoryPath', $repository, '-BindingsPath', $otherRegistry) 4
            Assert-True ($override.status -ceq 'binding_required' -and $override.bindingsPath -ceq $otherRegistry) 'The explicit registry must override the installed registry pin.'
            # Native skills now name their agent explicitly; installed entrypoints must accept it too.
            $discovered = Invoke-Catalog $commands.Catalog (@('skills', 'list', '-Agent', $agent) + $common)
            Assert-True ($discovered.agent -ceq $agent -and $discovered.complete) 'Documented installed catalog rejected its matching agent.'
        }
        finally { Pop-Location }
        $nativeSkill = Join-Path $destination 'sample-review/SKILL.md'
        # Prove show reads the native installed copy, not the copy in its runtime.
        Add-Content -LiteralPath $nativeSkill -Value "`nInstalled-only test instruction." -Encoding utf8NoBOM
        $detail = Invoke-Catalog $entry (@('skills', 'show', 'sample-review') + $common)
        Assert-True ($detail.skills[0].path -ceq $nativeSkill -and $detail.skills[0].content -ceq [IO.File]::ReadAllText($nativeSkill)) 'Installed show used an alternate skill copy.'

        # Explicit show must not read an unrelated native skill body or header.
        $binderSkill = Join-Path $destination 'project-binding/SKILL.md'
        Move-Item -LiteralPath $binderSkill -Destination "$binderSkill.saved"
        try {
            $direct = Invoke-Catalog $entry (@('skills', 'show', 'sample-review') + $common)
            Assert-True ($direct.skills[0].name -ceq 'sample-review') 'Explicit selection required an unrelated skill.'
            $partial = Invoke-Catalog $entry (@('skills', 'list') + $common)
            Assert-True (-not $partial.complete -and $partial.skills.Count -eq 1 -and $partial.skills[0].name -ceq 'sample-review') 'An unreadable installed header blocked every entry.'
            Assert-True ($partial.diagnostics[0].name -ceq 'project-binding') 'Missing installed header was not diagnosed.'
        }
        finally { Move-Item -LiteralPath "$binderSkill.saved" -Destination $binderSkill }

        $dependency = Join-Path $destination 'project-binding/scripts/runtime/profiles/sample/contracts/review-output.md'
        Move-Item -LiteralPath $dependency -Destination "$dependency.saved"
        try {
            $stillListed = Invoke-Catalog $entry (@('skills', 'list') + $common)
            Assert-True ($stillListed.skills.Count -eq 2) 'Listing eagerly resolved operation dependencies.'
            $missing = Invoke-Catalog $entry (@('skills', 'show', 'sample-review') + $common)
            Assert-True (-not $missing.complete -and $missing.skills[0].content -ceq [IO.File]::ReadAllText($nativeSkill)) 'Missing operation dependency withheld inspection instructions.'
            Assert-True ($missing.diagnostics.Count -eq 1 -and $missing.diagnostics[0].code -ceq 'dependency_missing' -and $missing.diagnostics[0].path -ceq $dependency) 'Show concealed an unresolved dependency.'
            $contract = @($missing.skills[0].contracts | Where-Object { $_.id -ceq 'sample.review-output/1' })[0]
            Assert-True (-not $contract.available -and $contract.missingPaths[0] -ceq $dependency) 'Contract file availability was incorrect.'
        }
        finally { Move-Item -LiteralPath "$dependency.saved" -Destination $dependency }

        # The actual persistence API, not catalog success, protects the output.
        $schema = Join-Path $destination 'project-binding/scripts/runtime/profiles/sample/schemas/documentation-record.schema.json'
        $payload = [pscustomobject]@{
            authoringContract = 'sample.review-output/1'; mode = 'review'; boundary = 'Discovery dependency fixture'
            baseline = [pscustomobject]@{ commit = ('0' * 40); treeState = 'clean' }
            documentPaths = @('findings.md'); status = 'paused'; summary = 'Focused review fixture.'
            authorityReferences = @('test:owner'); evidenceReferences = @('test:source')
            validationRecordIds = @(); limitations = @('Synthetic fixture.')
            stopReason = 'Review complete; no implementation authorized.'; nextAction = 'Inspect findings.'
        }
        $record = New-VoidAgentRecordEnvelope -RecordType documentation -RecordId "discovery-$agent" `
            -AgentId $agent -AdapterId "$agent-native" -ProfileId sample -ProfileRevision 1 `
            -Payload $payload -DocumentationSchemaPath $schema
        $protected = Join-Path $testRoot "$agent-protected.json"
        $newOutput = Join-Path $testRoot "$agent-new.json"
        Save-VoidAgentRecord -Record $record -Path $protected -DocumentationSchemaPath $schema | Out-Null
        $protectedHash = (Get-FileHash -LiteralPath $protected).Hash
        $schemaText = [IO.File]::ReadAllText($schema)
        Move-Item -LiteralPath $schema -Destination "$schema.saved"
        try {
            $inspection = Invoke-Catalog $entry (@('skills', 'show', 'sample-review') + $common)
            Assert-True (-not $inspection.complete -and $inspection.diagnostics[0].path -ceq $schema) 'Missing schema was not visible during inspection.'
            foreach ($target in @($protected, $newOutput)) {
                Assert-Rejected { Save-VoidAgentRecord -Record $record -Path $target -DocumentationSchemaPath $schema } '*Schema does not exist*'
            }
            Assert-True (-not (Test-Path -LiteralPath $newOutput) -and (Get-FileHash -LiteralPath $protected).Hash -ceq $protectedHash) 'Missing schema allowed a destination effect.'
        }
        finally { Move-Item -LiteralPath "$schema.saved" -Destination $schema }
        try {
            [IO.File]::WriteAllText($schema, '{ invalid schema')
            foreach ($target in @($protected, $newOutput)) {
                Assert-Rejected { Save-VoidAgentRecord -Record $record -Path $target -DocumentationSchemaPath $schema } '*JSON contract validation failed*'
            }
            Assert-True (-not (Test-Path -LiteralPath $newOutput) -and (Get-FileHash -LiteralPath $protected).Hash -ceq $protectedHash) 'Invalid schema allowed a destination effect.'
        }
        finally { [IO.File]::WriteAllText($schema, $schemaText) }
        Save-VoidAgentRecord -Record $record -Path $newOutput -DocumentationSchemaPath $schema | Out-Null
        Assert-True ((Read-VoidAgentRecord -Path $newOutput -DocumentationSchemaPath $schema).recordId -ceq $record.recordId) 'Restoring the genuine prerequisite did not restore record persistence.'

        $manifestPath = Join-Path $destination 'void-package.json'
        $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
        $manifest.skills = @('project-binding')
        $manifest | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $manifestPath -Encoding utf8NoBOM
        $mismatch = Invoke-Catalog $entry (@('skills', 'list') + $common) 1
        Assert-True ($mismatch.message -like '*inventory*') 'An incompatible installed inventory was accepted.'
    }

    $withoutAgent = Invoke-Catalog $sourceEntry (@('skills', 'list') + $common + @('-ProfilesPath', $profiles)) 1
    Assert-True ($withoutAgent.message -like '*Specify -Agent*') 'Source discovery silently chose an agent.'
    Assert-True ((Get-FileHash -LiteralPath $bindings).Hash -ceq $bindingHash) 'Discovery changed the binding registry.'
    Assert-True ((Get-FileHash -LiteralPath $projectFile).Hash -ceq $projectHash) 'Discovery changed project content.'
    Assert-True ((@(& git -C $repository status --porcelain=v1 --untracked-files=all) -join "`n") -ceq $gitBefore) 'Discovery changed the repository state.'

    $stored = Get-Content -Raw -LiteralPath $bindings | ConvertFrom-Json
    $stored.bindings[0].profileRevision = 'stale'
    $stored | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $bindings -Encoding utf8NoBOM
    $stale = Invoke-Catalog $sourceEntry (@('skills', 'list') + $common + @('-Agent', 'codex', '-ProfilesPath', $profiles)) 6
    Assert-True ($stale.status -ceq 'profile_revision_mismatch') 'Discovery bypassed binding revision checks.'
    Write-Output "PASS: $script:assertions skill discovery assertions"
}
finally {
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
