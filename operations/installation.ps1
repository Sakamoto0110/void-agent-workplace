# Report the selected installation without creating bindings or changing state.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
try {
    $root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')).TrimEnd('/','\')
    . (Join-Path $root 'src/VoidAgent.Filesystem/Storage.ps1')
    function PlainPath([string]$value) {
        $path = [IO.Path]::GetFullPath($value)
        for ($cursor = $path; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
            $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
            if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Installation discovery cannot traverse reparse points.' }
        }
        return $path
    }
    $version = Get-Content -LiteralPath (PlainPath (Join-Path $root 'version.json')) -Raw | ConvertFrom-Json -AsHashtable
    $contextPath = Join-Path (Get-VawStateDirectory $root Selection) 'installation.json'
    if (-not (Test-Path -LiteralPath $contextPath -PathType Leaf)) {
        @{ status='installation_context_unconfigured'; repositoryRoot=$root; platformVersion=$version.version; message='No local installation selection is configured. This is not evidence of corruption. Use an explicitly authorized installation or project binding; do not create one automatically.' } | ConvertTo-Json -Depth 8
        exit 4
    }
    $context = Get-Content -LiteralPath (PlainPath $contextPath) -Raw | ConvertFrom-Json -AsHashtable
    if ($context.schemaVersion -ne 1 -or -not $context.activationPath) { throw 'Unsupported installation context.' }
    $activationPath = if ([IO.Path]::IsPathRooted($context.activationPath)) { PlainPath $context.activationPath } else { PlainPath (Join-Path $root $context.activationPath) }
    $active = Get-Content -LiteralPath $activationPath -Raw | ConvertFrom-Json -AsHashtable
    $activeRoot = (PlainPath $active.infrastructureRoot).TrimEnd('/','\')
    $result = @{ repositoryRoot=$root; activeRoot=$activeRoot; activationPath=$activationPath; platformVersion=$active.platformVersion; profileRevision=$active.profileRevision; workplaceRevision=$active.workplaceRevision; workplacePath=$active.workplacePath; bindingsPath=$active.bindingsPath; packages=@($active.packages); transitionGuide=(Join-Path $activeRoot 'docs/agent-transition.md'); validation='Routing observation only; content qualification and acceptance are separate.' }
    if (-not $root.Equals($activeRoot,[StringComparison]::OrdinalIgnoreCase)) {
        $result.status='retained_installation'
        $result.message='This copy is retained for inspection or recovery. The active installation is reported in activeRoot. Preserve pending work and original checkpoint pins; reconcile the active instructions before continuing. Do not rebind or repair this copy to make it active.'
        $result | ConvertTo-Json -Depth 12
        exit 12
    }
    $mode = Get-VawGenerationContext $root
    $result.hostVersion = $version.version
    $result.inspectionOnly = $mode.inspectionOnly
    if ($mode.inspectionOnly) {
        if (!$activationPath.Equals($mode.activationPath, [StringComparison]::OrdinalIgnoreCase)) { throw 'The selector changed during inspection.' }
        $verified = Test-VawGenerationInventory $root $active
        $result.verifiedManifests = $verified.files
    }
    $windowPath = Join-Path (Get-VawStateDirectory $root Selection) 'maintenance-window.json'
    if (Test-Path -LiteralPath $windowPath -PathType Leaf) {
        $window = Get-Content -LiteralPath (PlainPath $windowPath) -Raw | ConvertFrom-Json -AsHashtable
        $result.maintenanceState=$window.status
        if ($window.status -in @('paused','failed')) {
            $result.status='maintenance_paused'
            $result.message='An attended installation transition has paused this scope. Preserve work and inspect its recorded state; do not repair bindings or resume writers.'
            $result | ConvertTo-Json -Depth 12
            exit 13
        }
    }
    if ($mode.inspectionOnly) {
        $result.status='inspection_only'
        $result.message='The selected older generation can be inspected. Keep its packages, registry and original reader together for recovery. Do not start writers.'
        $result | ConvertTo-Json -Depth 12
        exit 0
    }
    $result.status='active_installation'
    $result.message='Resolve the applicable project or dedicated maintenance profile. Existing records keep their original meaning; no historical workflow or campaign is resumed by this selection.'
    $result | ConvertTo-Json -Depth 12
    exit 0
} catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json -Depth 5
    exit 1
}
