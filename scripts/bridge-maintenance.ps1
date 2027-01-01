# Dot-source in an offline transition controller. Hold the returned stream for
# the entire storage operation. Closing the stream alone leaves the pause durable.
. "$PSScriptRoot/../src/VoidAgent.Filesystem/Storage.ps1"

function Enter-VawBridgeMaintenance {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RuntimeRoot, [Parameter(Mandatory)][guid]$Operation, [switch]$IfIdle)
    $ErrorActionPreference='Stop'
    if (![IO.Path]::IsPathFullyQualified($RuntimeRoot) -or $Operation -eq [guid]::Empty) { throw 'Expected an absolute runtime and an operation ID.' }
    $root=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($RuntimeRoot))
    for ($parent=[IO.DirectoryInfo]::new($root); $parent; $parent=$parent.Parent) {
        if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked runtime path.' }
    }
    # Qualify each maintenance protocol explicitly. Never coerce arrays or
    # ambiguous version keys to a supported version.
    $unsupported='Bridge maintenance requires a verified 0.17.0.0 or 1.0.0.0 runtime and compatible binaries.'
    if (!(Test-Path -LiteralPath "$root/vaw.ps1" -PathType Leaf)) { throw $unsupported }
    try { $version = (Read-VawGenerationRecord "$root/version.json")['version'] }
    catch { throw $unsupported }
    if ($version -isnot [string] -or !@('0.17.0.0','1.0.0.0').Contains($version)) { throw $unsupported }
    # An offline transition can own a pause, but it cannot write an inspection-only selection.
    Assert-VawWritableGeneration -Root $root -RestrictOnly
    $pause=Join-Path $root 'installations/bridge.pause'
    $lock=Join-Path $root 'mcp/bridge.lock'
    $receipt=Join-Path $root "installations/bridge-$Operation.released"
    foreach ($path in "$root/installations","$root/mcp",$pause,$lock,$receipt) {
        if ([IO.FileInfo]::new($path).LinkTarget -or [IO.DirectoryInfo]::new($path).LinkTarget) { throw 'Linked maintenance path.' }
    }
    if (Test-Path -LiteralPath $receipt) { throw 'Use a new operation ID.' }
    [void][IO.Directory]::CreateDirectory("$root/installations")
    [void][IO.Directory]::CreateDirectory("$root/mcp")
    $lease=$null
    try {
        # A standalone instance command must never pause a live session just
        # because a cold snapshot or maintenance operation was requested.
        if ($IfIdle) {
            try { $lease=[IO.File]::Open($lock,'OpenOrCreate','ReadWrite','None') }
            catch [IO.IOException] { throw 'Bridge in use. Close its writers before offline maintenance.' }
        }
        if (![IO.File]::Exists($pause)) {
            $file=[IO.File]::Open($pause,'CreateNew','Write','None')
            try {
                $file.Write([Text.Encoding]::ASCII.GetBytes($Operation.ToString()))
                $file.Flush($true)
            } finally { $file.Dispose() }
        }
        if ([IO.File]::ReadAllText($pause) -cne $Operation.ToString()) { throw 'Another maintenance owner holds the pause.' }
        if (!$lease) { $lease=[IO.File]::Open($lock,'OpenOrCreate','ReadWrite','None') }
        if ([IO.File]::ReadAllText($pause) -cne $Operation.ToString() -or [IO.File]::Exists($receipt)) {
            throw 'The maintenance owner changed while waiting.'
        }
        return [pscustomobject]@{Stream=$lease; Pause=$pause; Receipt=$receipt; Operation=$Operation}
    } catch { if ($lease) { $lease.Dispose() }; throw }
}

function Exit-VawBridgeMaintenance {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Lease, [Parameter(Mandatory)][guid]$Operation)
    $ErrorActionPreference='Stop'
    if (!$Lease.Stream.CanWrite -or $Lease.Operation -ne $Operation) { throw 'A matching live exclusive lease is required.' }
    $root=[IO.Directory]::GetParent($Lease.Stream.Name).Parent.FullName
    $pause=Join-Path $root 'installations/bridge.pause'
    $receipt=Join-Path $root "installations/bridge-$Operation.released"
    if ($Lease.Stream.Name -ne (Join-Path $root 'mcp/bridge.lock') -or $pause -ne $Lease.Pause -or
        $receipt -ne $Lease.Receipt -or [IO.File]::ReadAllText($pause) -cne $Operation.ToString()) {
        throw 'Refusing to release a different maintenance pause.'
    }
    [IO.File]::Move($pause,$receipt)
    $Lease.Stream.Dispose()
}
