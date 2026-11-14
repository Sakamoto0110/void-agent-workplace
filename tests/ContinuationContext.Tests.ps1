param(
    [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'),
    [string]$ScriptsPath = (Join-Path $PSScriptRoot '../scripts')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $InfrastructureRoot 'src/VoidAgent.State/VoidAgent.State.psm1') -Force
Import-Module (Join-Path $InfrastructureRoot 'src/VoidAgent.Continuity/VoidAgent.Continuity.psm1') -Force
$definition = Join-Path $InfrastructureRoot 'capabilities/workflow-state/state-machine.json'
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('vaw-continuation-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($fixture) | Out-Null
$script:assertions = 0
function Assert([bool]$value, [string]$message) { $script:assertions++; if (-not $value) { throw $message } }
function Reject([scriptblock]$action, [string]$message) {
    $rejected = $false
    try { & $action | Out-Null } catch { $rejected = $true }
    Assert $rejected $message
}
function Clone($value) { $value | ConvertTo-Json -Depth 30 | ConvertFrom-Json }
try {
    & git -C $fixture init --quiet
    & git -C $fixture -c user.name=Test -c user.email=test@example.test commit --allow-empty -m baseline --quiet
    $context = @{ProfileId='sample'; ProfileRevision='1'}
    $move = @{DefinitionPath=$definition; AgentId='test'; AdapterId='test'; Reason='Continuation test'}
    $workflow = New-VoidAgentWorkflowRecord -DefinitionPath $definition -RecordId current -AgentId test -AdapterId test @context
    $workflow = Move-VoidAgentWorkflowRecord -Record $workflow -Event start @move @context
    $workflow = Move-VoidAgentWorkflowRecord -Record $workflow -Event pause @move @context
    $before = $workflow | ConvertTo-Json -Depth 30 -Compress
    Reject { Move-VoidAgentWorkflowRecord -Record $workflow -Event resume @move } 'Missing current context accepted.'
    Reject { Move-VoidAgentWorkflowRecord -Record $workflow -Event resume @move -ProfileId sample -ProfileRevision 2 } 'Changed profile accepted.'
    Assert (($workflow | ConvertTo-Json -Depth 30 -Compress) -ceq $before) 'Rejected transition mutated memory.'
    $checkpoint = New-VoidAgentContinuityCheckpoint -WorkflowRecord $workflow -RecordId current-pause -RepositoryPath $fixture -AgentId test -AdapterId test -NextAction 'Await review' @context
    Assert (-not (Test-VoidAgentContinuityCheckpoint -Checkpoint $checkpoint -RepositoryPath $fixture).Compatible) 'Scoped checkpoint accepted missing context.'
    Assert (Test-VoidAgentContinuityCheckpoint -Checkpoint $checkpoint -RepositoryPath $fixture @context).Compatible 'Matching current context rejected.'
    foreach ($version in @('0.7.0.0', '0.8.0.1')) {
        $old = Clone $workflow
        $old.platformVersion = $version
        $path = Join-Path $fixture ('old-' + $version + '.json')
        $old | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $path -Encoding utf8NoBOM
        $hash = (Get-FileHash -LiteralPath $path).Hash
        Assert ((Read-VoidAgentWorkflowRecord -Path $path).platformVersion -ceq $version) 'Historical workflow unreadable.'
        Reject { Move-VoidAgentWorkflowRecord -Record $old -Event resume @move @context } 'Cross-version transition accepted.'
        Reject { Save-VoidAgentWorkflowRecord -Record $old -Path (Join-Path $fixture 'rewrite.json') @context } 'Cross-version write accepted.'
        Reject { New-VoidAgentContinuityCheckpoint -WorkflowRecord $old -RecordId rewrite -RepositoryPath $fixture -AgentId test -AdapterId test -NextAction 'Stop' @context } 'Checkpoint laundered an old workflow.'
        $output = @(& pwsh -NoProfile -File (Join-Path $ScriptsPath 'move-workflow-state.ps1') -RecordPath $path -Event resume -AgentId test -AdapterId test -Reason probe -ProfileId sample -ProfileRevision 1 2>&1)
        Assert ($LASTEXITCODE -ne 0 -and ($output -join ' ') -like '*Historical record platform*') 'CLI cross-version guard missing.'
        Assert ((Get-FileHash -LiteralPath $path).Hash -ceq $hash) 'Rejected CLI changed old record bytes.'
        $oldCheckpoint = Clone $checkpoint
        $oldCheckpoint.platformVersion = $version
        $checkpointPath = Join-Path $fixture ('checkpoint-' + $version + '.json')
        $oldCheckpoint | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $checkpointPath -Encoding utf8NoBOM
        $checkpointHash = (Get-FileHash -LiteralPath $checkpointPath).Hash
        Assert ((Read-VoidAgentContinuityCheckpoint -Path $checkpointPath).platformVersion -ceq $version) 'Historical checkpoint unreadable.'
        Assert (-not (Test-VoidAgentContinuityCheckpoint -Checkpoint $oldCheckpoint -RepositoryPath $fixture @context).Compatible) 'Cross-version checkpoint accepted.'
        Reject { Save-VoidAgentContinuityCheckpoint -Checkpoint $oldCheckpoint -Path (Join-Path $fixture 'rewrite-checkpoint.json') @context } 'Old checkpoint rewritten.'
        $output = @(& pwsh -NoProfile -File (Join-Path $ScriptsPath 'test-continuity-checkpoint.ps1') -CheckpointPath $checkpointPath -RepositoryPath $fixture -ProfileId sample -ProfileRevision 1 2>&1)
        Assert ($LASTEXITCODE -ne 0 -and ($output -join ' ') -like '*Historical record platform*') 'CLI checkpoint version guard missing.'
        Assert ((Get-FileHash -LiteralPath $checkpointPath).Hash -ceq $checkpointHash) 'Checking changed old checkpoint bytes.'
    }
    $currentPath = Join-Path $fixture 'current.json'
    Save-VoidAgentWorkflowRecord -Record $workflow -Path $currentPath @context | Out-Null
    $resumed = Move-VoidAgentWorkflowRecord -Record (Clone $workflow) -Event resume @move @context
    Save-VoidAgentWorkflowRecord -Record $resumed -Path $currentPath -ExpectedRevision $workflow.revision @context | Out-Null
    Assert ((Read-VoidAgentWorkflowRecord -Path $currentPath).payload.state -ceq 'active') 'Current continuation failed.'
    $cpPath = Join-Path $fixture 'current-checkpoint.json'
    Save-VoidAgentContinuityCheckpoint -Checkpoint $checkpoint -Path $cpPath @context | Out-Null
    Reject { Save-VoidAgentContinuityCheckpoint -Checkpoint $checkpoint -Path $cpPath @context } 'Existing checkpoint overwritten.'
    Write-Output "PASS: $script:assertions continuation context assertions"
}
finally {
    $full = [IO.Path]::GetFullPath($fixture)
    if ((Split-Path $full) -ne [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/') -or (Split-Path $full -Leaf) -notlike 'vaw-continuation-*') { throw 'Unsafe cleanup' }
    Remove-Item -LiteralPath $full -Recurse -Force
}
