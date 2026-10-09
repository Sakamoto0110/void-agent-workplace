param([string]$InputPath, [string]$ContextPath, [string]$OutputPath)
$ErrorActionPreference = 'Stop'
$context = Get-Content -Raw -LiteralPath $ContextPath | ConvertFrom-Json
Import-Module (Join-Path $context.runtimeRoot 'src/VoidAgent.State/VoidAgent.State.psm1')
$definition = Join-Path $context.runtimeRoot 'capabilities/workflow-state/state-machine.json'
$record = New-VoidAgentWorkflowRecord -DefinitionPath $definition -RecordId controller-fixture -AgentId synthetic -AdapterId controller-fixture
Save-VoidAgentWorkflowRecord -Record $record -Path $context.workflowPath -DefinitionPath $definition | Out-Null
@{recordPath = $context.workflowPath; state = $record.payload.state} |
    ConvertTo-Json | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
