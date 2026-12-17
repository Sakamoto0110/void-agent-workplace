param(
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{12}$')][string]$RunId,
    [ValidateSet('CandidateVAW','FinalVAW','ReviewedVAW')][string]$CandidateDirectory='CandidateVAW',
    [Parameter(Mandatory)][string]$Stage
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version Latest
$runner = if ($CandidateDirectory -eq 'ReviewedVAW') { 'ReviewedTransition' } else { 'Transition' }
if ($PSScriptRoot -ine "V:\BuildInputs\$runner" -or $env:USERNAME -cne 'VawLab' -or
    $env:GIT_ALLOW_PROTOCOL -cne 'file' -or $env:GIT_CONFIG_NOSYSTEM -ne '1' -or !$env:VAW_LAB_PHYSICAL_ROOT) {
    throw 'Run inside the deployment laboratory.'
}
$root = "V:\Recovery\tr-$RunId"
$runtime = "$root\VAW"
$previous = "$root\previous"
$next = "$root\next"
$report = [ordered]@{runId=$RunId;stage=$Stage;candidateDirectory=$CandidateDirectory}
$workspaceIds = @('first','second')
$soloIds = @('standalone-deployment-lab','pixie-sdk-consumer-lab')
$agents = @('codex','claude')

function Assert-Plain([string]$Path) {
    if ($Path -notmatch '^V:\\' -or [IO.Path]::GetFullPath($Path) -ine $Path) { throw "Invalid path at $Path." }
    for ($folder=$Path; $folder; $folder=[IO.Path]::GetDirectoryName($folder)) {
        if ([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint) { throw "Link at $folder." }
    }
}
function New-Folder([string]$Path) {
    if (($Path -ine $root -and !$Path.StartsWith("$root\",[StringComparison]::OrdinalIgnoreCase)) -or
        [IO.Path]::GetFullPath($Path) -ine $Path) { throw "Unexpected directory $Path." }
    [void][IO.Directory]::CreateDirectory($Path)
    Assert-Plain $Path
}
function Read-Json([string]$Path) {
    Assert-Plain $Path
    Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable -Depth 70
}
function Write-Json([string]$Path,$Value) {
    New-Folder ([IO.Path]::GetDirectoryName($Path))
    if (Test-Path -LiteralPath $Path) { throw "Unexpected existing target $Path." }
    [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 70))
}
function Hash([string]$Path) { (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant() }
function Get-Files([string]$Folder) {
    Assert-Plain $Folder
    $map = [ordered]@{}
    foreach ($item in Get-ChildItem -Force -Recurse -LiteralPath $Folder | Sort-Object FullName) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Link in $Folder." }
        if (!$item.PSIsContainer) { $map[$item.FullName] = Hash $item.FullName }
    }
    return $map
}
function Copy-Tree([string]$From,[string]$To) {
    New-Folder $To
    $files = Get-Files $From
    foreach ($source in $files.Keys) {
        $destination = "$To\$([IO.Path]::GetRelativePath($From,$source))"
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
        [IO.File]::Copy($source,$destination)
        if ((Hash $destination) -cne $files[$source]) { throw "Copy changed $source." }
    }
}
function Invoke-Cli([string]$Command,[string[]]$Params,[int[]]$Exits=@(0)) {
    $lines = & pwsh -NoProfile -NonInteractive -File $Command @Params 2>&1
    if ($LASTEXITCODE -notin $Exits) { throw "Unexpected exit $LASTEXITCODE for $Command $Params. $lines" }
    return ($lines -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 64
}
Assert-Plain 'V:\Recovery'
Assert-Plain $root
switch ($Stage) {
    'Prepare' { . "$PSScriptRoot\Prepare.ps1" }
    { $_ -in 'Before','Candidate','After','Locator' } { . "$PSScriptRoot\Check.ps1" }
    { $_ -in 'Interrupt','Resume','Upgrade','Refresh','Return' } { . "$PSScriptRoot\Swap.ps1" }
    default { throw 'Unknown transition step.' }
}
$report | ConvertTo-Json -Depth 48
if ($Stage -eq 'Interrupt') { [Environment]::Exit(73) }
