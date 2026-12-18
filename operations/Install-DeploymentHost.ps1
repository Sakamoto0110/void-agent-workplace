# Select a previously qualified, self-contained Windows agent host.
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Executable,
      [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
      [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}$')][string]$Sha256,
      [ValidatePattern('^[0-9a-f]{64}$')][string]$PreviousSelectorSha256)
$ErrorActionPreference='Stop'
$runtime=Split-Path -Parent $PSScriptRoot
. "$PSScriptRoot/deployment-host.ps1"
$inputFile=Get-Item -LiteralPath $Executable -Force
if ($inputFile.Name -cne 'Vaw.Deployment.Agent.exe' -or ($inputFile.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
    (Get-FileHash -LiteralPath $inputFile.FullName).Hash -ine $Sha256 -or
    $inputFile.VersionInfo.ProductVersion -cnotlike "*+$Revision" -or (git -C $runtime rev-parse HEAD) -cne $Revision) {
    throw 'The approved agent binary, build revision and selected runtime must match.'
}
if (!$PSCmdlet.ShouldProcess($runtime, "Select GitHub CLI agent host $Revision")) {return}
function New-HostDirectory([string]$Relative) {
    $dir=$runtime
    foreach ($part in $Relative.Split('/')) {
        $dir=Join-Path $dir $part
        if (![IO.Directory]::Exists($dir)) {[void][IO.Directory]::CreateDirectory($dir)}
        if ([IO.File]::GetAttributes($dir) -band [IO.FileAttributes]::ReparsePoint) {throw 'Linked directory.'}
    }
    $dir
}
$dir=New-HostDirectory "tools/vaw/deployment/win-x64/$Revision"
$registry=New-HostDirectory 'registry/deployment-host'
$current=Join-Path $registry 'current.json'
$target=Join-Path $dir 'Vaw.Deployment.Agent.exe'
$lease=[IO.File]::Open((Join-Path $registry 'select.lock'),'OpenOrCreate','ReadWrite','None')
try {
    if ([IO.File]::Exists($current)) {
        $original=Get-VawDeploymentHost -RuntimeRoot $runtime
        if ($original -ceq $target -and (Get-FileHash -LiteralPath $target).Hash -ieq $Sha256) {return $target}
        if (!$PreviousSelectorSha256 -or (Get-FileHash -LiteralPath $current).Hash -ine $PreviousSelectorSha256) {
            throw 'Review the prior selector before changing the host.'
        }
    } elseif ($PreviousSelectorSha256) {throw 'Missing expected agent selector.'}
    if (![IO.File]::Exists($target)) { [IO.File]::Copy($inputFile.FullName,$target,$false) }
    if (([IO.File]::GetAttributes($target) -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-FileHash -LiteralPath $target).Hash -ine $Sha256 -or
        (& $target --version) -cne 'VAW deployment/1 GitHub CLI' -or $LASTEXITCODE -ne 0) {throw 'Agent host probe failed.'}
    $pin=[ordered]@{schemaVersion=1;revision=$Revision;sha256=$Sha256.ToLowerInvariant()}
    $tmp=Join-Path $registry "$([guid]::NewGuid()).pending"
    [IO.File]::WriteAllText($tmp,($pin|ConvertTo-Json -Compress))
    if ($PreviousSelectorSha256) {
        [IO.File]::Replace($tmp,$current,(Join-Path $registry "$([guid]::NewGuid()).previous.json"))
    } else { [IO.File]::Move($tmp,$current) }
    Get-VawDeploymentHost -RuntimeRoot $runtime
} finally { $lease.Dispose() }
