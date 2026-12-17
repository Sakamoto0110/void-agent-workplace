$workspaceId = 'pixie-deployment-lab'
$workspace = 'PixieEngineWorkspace'
$projects = [ordered]@{
    'standalone-deployment-lab' = 'StandaloneProject'
    'pixieengine-lab' = "$workspace\PixieEngine"
    'pixieeditor-lab' = "$workspace\PixieEditor"
    'pixieinspector-lab' = "$workspace\PixieInspector"
    'pixielib-lab' = "$workspace\PixieLib"
    'pixie-sdk-consumer-lab' = "$workspace\PixieEngine_ConsumerTests\sdk-consumer"
}
function Test-WorkspaceMember([string]$Id) {
    return [IO.Path]::GetDirectoryName($projects[$Id]) -eq $workspace
}
