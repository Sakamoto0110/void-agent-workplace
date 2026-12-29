#Requires -Version 7.5
# Produce plain, self-contained source. The generated file has no installation
# registry, downloader for scripts, product identifiers or local inputs.
function Get-CompositionBootstrapBytes {
    $scripts = Split-Path -Parent $PSScriptRoot
    $source = Join-Path (Split-Path -Parent $scripts) 'src/VoidAgent.Composition'
    $header = @'
#Requires -Version 7.5
# Generated from the reviewed VAW composition reader. Inspect before running.
# The default action only reports the pins, existing checkouts and missing members.
[CmdletBinding()]
param(
    [ValidateSet('inspect','acquire','preview','prepare','verify','restore')][string]$Action='inspect',
    [string]$Revision,
    [string]$PlanId,
    [string]$OperationId,
    [ValidateRange(0,[long]::MaxValue)][long]$MaxBytes=16MB,
    [ValidateRange(0,[long]::MaxValue)][long]$SourceBytes=0
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$standalone = $true
$Root = $DefinitionRoot = $PSScriptRoot
$runtimePath = 'standalone'
$Mode = 'qualified'
function Get-CompositionBootstrapBytes { return ,([IO.File]::ReadAllBytes($PSCommandPath)) }
'@
    $authority = [IO.File]::ReadAllText((Join-Path $source 'Authority.ps1'))
    $entry = [IO.File]::ReadAllText((Join-Path $scripts 'workspace-composition.ps1'))
    $parts = @(
        $header
        $authority.Substring(0,$authority.IndexOf('function Get-CompositionGovernanceHistory ', [StringComparison]::Ordinal))
        foreach ($name in 'Transaction','Definition','FreshSources','Requirements') {
            [IO.File]::ReadAllText((Join-Path $source "$name.ps1"))
        }
        [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Solutions.ps1'))
        $entry.Substring($entry.IndexOf('# Shared workspace entry point', [StringComparison]::Ordinal))
    )
    $lf = [string][char]10
    $body = $parts -join $lf
    $body = ($body -replace '\r\n?', $lf) -creplace '(?m)^#Requires -Version [\d.]+\n',''
    $bytes = [Text.Encoding]::UTF8.GetBytes('#Requires -Version 7.5' + $lf + $body.Trim() + $lf)
    if ($bytes.Length -gt 256KB) { throw 'The portable bootstrap exceeds the file budget.' }
    return ,$bytes
}

function New-CompositionRootFiles {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DefinitionRoot, [string]$Revision)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $source = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'src/VoidAgent.Composition'
    . (Join-Path $source 'Transaction.ps1')
    . (Join-Path $source 'Definition.ps1')
    Assert-CompositionGitEnvironment
    if (!$Revision) {
        $Revision = & git --no-optional-locks --no-lazy-fetch -C $DefinitionRoot rev-parse --verify HEAD
        if ($LASTEXITCODE) { throw 'Missing legacy definition revision.' }
    }
    $legacy = Read-CompositionDefinition $DefinitionRoot $Revision
    if ($legacy.Definition.schemaVersion -ne 1) { throw 'Expected the reviewed five-file legacy composition.' }
    $files = [ordered]@{}
    foreach ($name in '.gitattributes','workplace.json','recipes/solution.json','README.md') {
        $path = [IO.Path]::GetFullPath($name,$DefinitionRoot)
        $lease = [VoidAgent.CompositionLease]::Open($path,$false,256KB)
        if (!$lease) { throw "Missing source file '$name'." }
        try { $bytes = $lease.ReadBytes() } finally { $lease.Dispose() }
        if ((Get-CompositionDigest $bytes) -cne $legacy.Files[$name]) { throw "Changed source file '$name'." }
        $files[$name] = $bytes
    }
    $encoding = [Text.UTF8Encoding]::new($false,$true)
    $lf = [string][char]10
    $legacy.Definition.schemaVersion = 2L
    $legacy.Definition.layout = 'workspace-root'
    $null = Get-CompositionOrder $legacy.Workplace $legacy.Definition
    $json = (ConvertTo-Json -InputObject $legacy.Definition -Depth 48) -replace '\r\n?', $lf
    $files['composition.json'] = $encoding.GetBytes($json + $lf)
    $files['.gitignore'] = $encoding.GetBytes((Get-CompositionIgnoreText))
    $files['Bootstrap.ps1'] = Get-CompositionBootstrapBytes
    $intro = @'
# Independent workspace

Clone this repository directly into the desired workspace directory.
The root records the integration. Each member keeps its own repository and
origin. Only workplace.json declares membership. The exact source commits,
package manifests and digests are in composition.json.

## Prepare a fresh clone

Use Windows, PowerShell 7.5+, Git, Visual Studio 2026 with MSBuild and the x64
C++ and CMake components, CMake 4.2+, Python 3 and the required .NET SDK.
Review the root commit and Bootstrap.ps1 before running it. No VAW installation
is required. On an installed workspace use the VAW composition command.

1. Run `./Bootstrap.ps1` for offline inspection. Review Revision, Pins,
   Members, Missing and Packages. Set `$revision` to the approved full
   workspace commit. Check access to every required product commit.
2. To fetch missing members, assign an approved positive byte budget to
   `$budget` and run `./Bootstrap.ps1 -Action acquire -Revision $revision -SourceBytes $budget`.
   Existing checkouts must be clean and match the pins. A retry reuses
   completed members. Provision the listed SDKs separately.
3. Run `$review = ./Bootstrap.ps1 -Action preview -Revision $revision`.
   Inspect `$review`, its tools, dependencies, output files and sizes.
4. After approval run `./Bootstrap.ps1 -Action prepare -Revision $revision -PlanId $review.PlanId`.
   Record the returned OperationId. Run `./Bootstrap.ps1 -Action verify -Revision $revision`
   and open the solution in Integration. To undo that operation, run
   `./Bootstrap.ps1 -Action restore -OperationId $operationId` with the recorded ID.

Keep the installation and all generated outputs private. Never force-add
excluded files. Preparation does not authorize builds or publication.
'@
    # Keep reviewed product-specific instructions after the legacy boilerplate.
    $old = $encoding.GetString($files['README.md'])
    $tail = $old.IndexOf('Build actions require separate authorization', [StringComparison]::Ordinal)
    if ($tail -ge 0) { $intro += $lf + $lf + $old.Substring($tail).Trim() }
    $files['README.md'] = $encoding.GetBytes(($intro -replace '\r\n?', $lf) + $lf)
    $files
}
