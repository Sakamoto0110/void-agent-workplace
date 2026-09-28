param(
    [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'),
    [string]$ScriptsPath = (Join-Path $PSScriptRoot '..\scripts')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.State\VoidAgent.State.psm1') -Force
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force
$definition = Join-Path $InfrastructureRoot 'capabilities\workflow-state\state-machine.json'
$schema = Join-Path $InfrastructureRoot 'schemas\records\workflow-state-record.schema.json'
$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Rejected { param([scriptblock]$Action, [string]$Message) $rejected = $false; try { & $Action | Out-Null } catch { $rejected = $true }; Assert-True $rejected $Message }
function Copy-Record { param($Record) return ($Record | ConvertTo-Json -Depth 30 | ConvertFrom-Json) }
function Move-TestRecord { param($Record, [string]$Event) return Move-VoidAgentWorkflowRecord -Record $Record -DefinitionPath $definition -Event $Event -AgentId claude -AdapterId test -Reason "Test $Event." }

$temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $temporaryBase ('VoidAgentWorkplace-workflow-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($temporaryBase + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($testRoot)).StartsWith('VoidAgentWorkplace-workflow-tests-', [StringComparison]::Ordinal)) { throw 'Unsafe test root.' }
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    $initial = New-VoidAgentWorkflowRecord -DefinitionPath $definition -RecordId workflow -AgentId codex -AdapterId test
    $active = Move-TestRecord (Copy-Record $initial) start
    $paused = Move-TestRecord (Copy-Record $active) pause
    Assert-True ($null -ne (Assert-VoidAgentRecord -Record $paused)) 'Valid cross-agent trajectory rejected.'
    foreach ($mutate in @(
        { param($r) $r.revision = 999; $r.payload.history = @() },
        { param($r) $r.payload.history[0].revision = 1 },
        { param($r) $r.payload.history[0].event = 'start' },
        { param($r) $r.payload.history[0].from = 'active' },
        { param($r) $r.payload.history[0].to = 'active' },
        { param($r) $r.payload.history[1].revision = 0 },
        { param($r) $r.payload.history[1].event = 'unknown' },
        { param($r) $r.payload.history[1].to = 'completed' },
        { param($r) $r.payload.history[2].from = 'ready' },
        { param($r) $r.payload.state = 'active' },
        { param($r) $r.payload.machineVersion = '2' }
    )) {
        $bad = Copy-Record $paused; & $mutate $bad
        Assert-True ($null -ne (Assert-VoidAgentJsonValue -Value $bad -SchemaPath $schema)) 'Semantic case must remain structurally valid.'
        $badPath = Join-Path $testRoot 'bad.json'
        Write-VoidAgentJsonFile -Path $badPath -Value $bad | Out-Null
        Assert-Rejected { Read-VoidAgentWorkflowRecord -Path $badPath } 'Workflow reader accepted an impossible trajectory.'
        Assert-Rejected { Read-VoidAgentRecord -Path $badPath } 'Generic reader bypassed semantic validation.'
        Assert-Rejected { Save-VoidAgentWorkflowRecord -Record $bad -Path (Join-Path $testRoot 'rejected.json') } 'Writer accepted an impossible trajectory.'
        Assert-Rejected { Move-TestRecord $bad resume } 'Transition accepted an impossible starting record.'
    }
    $terminal = Move-TestRecord (Copy-Record $active) complete
    Assert-Rejected { Move-TestRecord $terminal resume } 'Terminal state must not resume.'
    $terminal.revision = 3
    $terminal.payload.history += (Copy-Record $paused.payload.history[-1])
    $terminal.payload.history[-1].revision = 3
    $terminal.payload.history[-1].from = 'completed'
    $terminal.payload.state = 'paused'
    Assert-Rejected { Assert-VoidAgentRecord -Record $terminal } 'History must not continue past a terminal state.'

    $customPath = Join-Path $testRoot 'custom-machine.json'
    $custom = (Read-VoidAgentJsonFile -Path $definition).Value; $custom.machineId = 'sample.custom'
    Write-VoidAgentJsonFile -Path $customPath -Value $custom | Out-Null
    $customRecord = New-VoidAgentWorkflowRecord -DefinitionPath $customPath -RecordId custom -AgentId codex -AdapterId test
    Assert-True ($null -ne (Assert-VoidAgentRecord -Record $customRecord -StateMachineDefinitionPath $customPath)) 'Explicit custom definition rejected.'
    Assert-Rejected { Assert-VoidAgentRecord -Record $customRecord } 'Unselected machine must not be interpreted by guessing.'

    $path = Join-Path $testRoot 'workflow.json'
    Save-VoidAgentWorkflowRecord -Record $initial -Path $path | Out-Null
    $writerA = Read-VoidAgentWorkflowRecord -Path $path
    $writerB = Read-VoidAgentWorkflowRecord -Path $path
    $writerB = Move-TestRecord $writerB start
    Save-VoidAgentWorkflowRecord -Record $writerB -Path $path -ExpectedRevision 0 | Out-Null
    $paused = Move-TestRecord (Read-VoidAgentWorkflowRecord -Path $path) pause
    $savedHash = (Get-FileHash -LiteralPath $path).Hash
    $writerA = Move-TestRecord $writerA cancel
    Assert-Rejected { Save-VoidAgentWorkflowRecord -Record $writerA -Path $path -ExpectedRevision 0 } 'Stale writer overwrote newer persisted state.'
    Assert-True ((Get-FileHash -LiteralPath $path).Hash -ceq $savedHash) 'Stale rejection must preserve persisted bytes.'
    Assert-Rejected { Save-VoidAgentWorkflowRecord -Record $initial -Path $path } 'Create-only persistence overwrote an existing record.'
    Assert-Rejected { Save-VoidAgentWorkflowRecord -Record $paused -Path (Join-Path $testRoot 'missing.json') -ExpectedRevision 1 } 'Update recreated a missing record.'
    Assert-Rejected { Save-VoidAgentWorkflowRecord -Record $writerB -Path $path -ExpectedRevision 1 } 'Update must advance exactly one revision.'
    $rewrite = Copy-Record $paused; $rewrite.payload.history[0].reason = 'Rewritten past.'
    Assert-Rejected { Save-VoidAgentWorkflowRecord -Record $rewrite -Path $path -ExpectedRevision 1 } 'Update rewrote persisted history.'
    $rewrite = Copy-Record $paused; $rewrite.scope.profileId = 'other'
    Assert-Rejected { Save-VoidAgentWorkflowRecord -Record $rewrite -Path $path -ExpectedRevision 1 } 'Update changed workflow scope.'
    Save-VoidAgentWorkflowRecord -Record $paused -Path $path -ExpectedRevision 1 -WhatIf | Out-Null
    Assert-True ((Get-FileHash -LiteralPath $path).Hash -ceq $savedHash) 'WhatIf changed persisted state.'
    Save-VoidAgentWorkflowRecord -Record $paused -Path $path -ExpectedRevision 1 | Out-Null
    Assert-True ((Read-VoidAgentWorkflowRecord -Path $path).revision -eq 2) 'Valid update failed.'

    $cliOutput = @(& pwsh -NoProfile -File (Join-Path $ScriptsPath 'move-workflow-state.ps1') -RecordPath $path -Event resume -AgentId codex -AdapterId test -Reason 'CLI resume.' -ExpectedRevision 1 2>&1)
    Assert-True ($LASTEXITCODE -ne 0 -and ($cliOutput -join ' ') -like '*Stale*revision*') 'CLI did not reject a stale revision.'
    $cliOutput = @(& pwsh -NoProfile -File (Join-Path $ScriptsPath 'move-workflow-state.ps1') -RecordPath $path -Event resume -AgentId codex -AdapterId test -Reason 'CLI resume.')
    Assert-True ($LASTEXITCODE -eq 0 -and (($cliOutput -join "`n") | ConvertFrom-Json).revision -eq 3) 'CLI must guard updates with the revision it read.'
    Write-Output "PASS: $script:assertions workflow semantic and persistence assertions"
}
finally { if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force } }
