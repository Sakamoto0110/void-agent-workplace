# Select a previously qualified, self-contained Windows agent host.
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Executable,
      [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
      [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}$')][string]$Sha256,
      [ValidatePattern('^[0-9a-f]{64}$')][string]$PreviousSelectorSha256)
$ErrorActionPreference='Stop'
$runtime=Split-Path -Parent $PSScriptRoot
. "$PSScriptRoot/deployment-host.ps1"

function Assert-HostPath([string]$Path) {
    for ($part=[IO.Path]::GetFullPath($Path); $part; $part=[IO.Path]::GetDirectoryName($part)) {
        try { $attributes=[IO.File]::GetAttributes($part) }
        catch [IO.FileNotFoundException] { continue }
        catch [IO.DirectoryNotFoundException] { continue }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {throw "Linked host path: $part"}
    }
}
function Get-HostDigest([string]$Path) {
    Assert-HostPath $Path
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
function New-HostDirectory([string]$Relative) {
    $path=Join-Path $runtime $Relative
    Assert-HostPath $path
    [IO.Directory]::CreateDirectory($path).FullName
}
function Assert-HostSnapshot([string]$Path) {
    Assert-HostPath $Path
    $record=Join-Path $Path 'current.json'
    Assert-HostPath $record
    $pin=Get-Content -LiteralPath $record -Raw | ConvertFrom-Json -AsHashtable
    if ([IO.Directory]::GetFileSystemEntries($Path).Length -ne 2 -or
        $pin.schemaVersion -isnot [long] -or $pin.schemaVersion -notin 1,2 -or
        $pin.revision -isnot [string] -or $pin.revision -cnotmatch '\A[0-9a-f]{40}\z' -or
        $pin.sha256 -isnot [string] -or $pin.sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
        (Get-HostDigest (Join-Path $Path 'Vaw.Deployment.Agent.exe')) -cne $pin.sha256) {
        throw "Unexpected host recovery contents: $Path"
    }
}

if ($runtime -match '(^|[\\/])\.local([\\/]|$)') {throw 'Disposable host installation path.'}
$inputFile=Get-Item -LiteralPath $Executable -Force
if ($inputFile.PSIsContainer -or $inputFile.Name -cne 'Vaw.Deployment.Agent.exe' -or
    (Get-HostDigest $inputFile.FullName) -ine $Sha256 -or
    $inputFile.VersionInfo.ProductVersion -cnotlike "*+$Revision" -or (git -C $runtime rev-parse HEAD) -cne $Revision) {
    throw 'The approved agent binary, build revision and selected runtime must match.'
}
if (!$PSCmdlet.ShouldProcess($runtime, "Select GitHub CLI agent host $Revision")) {return}
$dir=New-HostDirectory 'tools/vaw/deployment/win-x64'
$registry=New-HostDirectory 'registry/deployment-host'
$current=Join-Path $registry 'current.json'
$target=Join-Path $dir 'Vaw.Deployment.Agent.exe'
$lock=Join-Path $registry 'select.lock'
Assert-HostPath $lock
$id=[guid]::NewGuid().ToString('N')
$candidate=Join-Path $dir "$id.pending.exe"
$selector=Join-Path $registry "$id.pending.json"
$snapshot=$null
$lease=[IO.File]::Open($lock,'OpenOrCreate','ReadWrite','None')
try {
    Assert-HostPath $current
    Assert-HostPath $target
    if ([IO.Directory]::Exists($current)) { throw 'Expected a regular agent selector.' }
    $original=Get-VawDeploymentHost -RuntimeRoot $runtime
    $replace=$original -ceq $target
    if ($original) {
        $old=Get-Content -LiteralPath $current -Raw | ConvertFrom-Json -AsHashtable
        $unchanged=$replace -and $old.revision -ceq $Revision -and $old.sha256 -ieq $Sha256
        if ((!$unchanged -or $PreviousSelectorSha256) -and (Get-HostDigest $current) -ine $PreviousSelectorSha256) {
            throw 'Review the prior selector before changing the host.'
        }
        if ($unchanged) {return $target}
        $recovery=New-HostDirectory 'recovery/deployment-host'
        $previous=Join-Path $recovery 'previous'
        $retired=Join-Path $recovery "$id.retired"
        Assert-HostPath $previous
        if (Test-Path -LiteralPath $previous) {Assert-HostSnapshot $previous}
    } elseif ($PreviousSelectorSha256) {throw 'Missing expected agent selector.'}
    if (!$replace -and (Test-Path -LiteralPath $target)) {throw 'Unregistered host at the installation path.'}

    [IO.File]::Copy($inputFile.FullName,$candidate,$false)
    if ((Get-HostDigest $candidate) -ine $Sha256) {throw 'Staged host changed.'}
    $probe=@(& $candidate --version)
    if ($LASTEXITCODE -ne 0 -or $probe.Count -ne 1 -or $probe[0] -cne 'VAW deployment/1 GitHub CLI') {
        throw 'Agent host probe failed.'
    }
    $pin=[ordered]@{schemaVersion=2;revision=$Revision;sha256=$Sha256.ToLowerInvariant()}
    [IO.File]::WriteAllText($selector,($pin|ConvertTo-Json -Compress))
    if ((Get-HostDigest $candidate) -ine $Sha256 -or (git -C $runtime rev-parse HEAD) -cne $Revision) {
        throw 'Staged host or selected revision changed.'
    }
    # Preserve the exact prior pair. A legacy host stays at its original path.
    if ($original) {
        if ((Get-HostDigest $current) -ine $PreviousSelectorSha256 -or (Get-HostDigest $original) -cne $old.sha256) {
            throw 'Agent host or selector changed during installation.'
        }
        $snapshot=New-HostDirectory "recovery/deployment-host/$id.pending"
        $savedExe=Join-Path $snapshot 'Vaw.Deployment.Agent.exe'
        $savedPin=Join-Path $snapshot 'current.json'
        if (!$replace) { [IO.File]::Copy($original,$savedExe,$false) }
    }
    if ($replace) { [IO.File]::Replace($candidate,$target,$savedExe) }
    else { [IO.File]::Move($candidate,$target) }
    try {
        if ($original) {
            if ((Get-HostDigest $current) -ine $PreviousSelectorSha256) {throw 'Selector changed before publication.'}
            [IO.File]::Replace($selector,$current,$savedPin)
        } else { [IO.File]::Move($selector,$current) }
    } catch {
        # Undo only our own binary swap while the original selector is still in force.
        $unchanged=if ($original) {(Get-HostDigest $current) -ieq $PreviousSelectorSha256} else {!(Test-Path -LiteralPath $current)}
        if ($unchanged -and (Get-HostDigest $target) -ieq $Sha256) {
            if ($replace -and (Get-HostDigest $savedExe) -ceq $old.sha256) {
                [IO.File]::Replace($savedExe,$target,$candidate)
            } elseif (!$replace) { [IO.File]::Move($target,$candidate) }
        }
        throw
    }
    $selected=Get-VawDeploymentHost -RuntimeRoot $runtime
    if ($selected -cne $target -or (Get-HostDigest $target) -ine $Sha256) {throw 'Verify the installed host and recovery files.'}
    if ($original) {
        if ((Get-HostDigest $savedPin) -ine $PreviousSelectorSha256) {throw 'Verify the saved selector.'}
        Assert-HostSnapshot $snapshot
        if ([IO.Directory]::Exists($previous)) { [IO.Directory]::Move($previous,$retired) }
        try { [IO.Directory]::Move($snapshot,$previous) }
        catch {
            if ([IO.Directory]::Exists($retired) -and !(Test-Path -LiteralPath $previous)) { [IO.Directory]::Move($retired,$previous) }
            throw
        }
        if ([IO.Directory]::Exists($retired)) {
            Assert-HostSnapshot $retired
            [IO.File]::Delete((Join-Path $retired 'Vaw.Deployment.Agent.exe'))
            [IO.File]::Delete((Join-Path $retired 'current.json'))
            [IO.Directory]::Delete($retired,$false)
        }
    }
    $selected
} finally {
    try {
        [IO.File]::Delete($candidate)
        [IO.File]::Delete($selector)
        # Discard only an empty staging directory or a duplicate of a still-selected legacy binary.
        if ($snapshot -and [IO.Directory]::Exists($snapshot)) {
            if (!$replace -and [IO.File]::Exists($savedExe) -and ![IO.File]::Exists($savedPin) -and
                (Get-HostDigest $current) -ieq $PreviousSelectorSha256 -and
                (Get-HostDigest $original) -ceq $old.sha256 -and (Get-HostDigest $savedExe) -ceq $old.sha256) {
                [IO.File]::Delete($savedExe)
            }
            if (![IO.Directory]::GetFileSystemEntries($snapshot).Length) { [IO.Directory]::Delete($snapshot,$false) }
        }
    } finally { $lease.Dispose() }
}
