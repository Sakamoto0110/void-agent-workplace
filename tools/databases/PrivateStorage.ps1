# Keep generated instances, maintenance journals and local review manifests
# out of both standalone governance repositories and enclosing repositories.
function Confirm-VawPrivateStorage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Parent, [switch]$Protect)
    $ErrorActionPreference = 'Stop'
    $seen = @{}
    foreach ($folder in $Parent, ([IO.Path]::GetDirectoryName($Parent))) {
        $top = & git -C $folder rev-parse --show-toplevel 2>$null
        if ($LASTEXITCODE) {
            for ($p = [IO.DirectoryInfo]::new($folder); $null -ne $p; $p = $p.Parent) {
                if (Test-Path -LiteralPath (Join-Path $p.FullName '.git')) { throw 'Cannot inspect the enclosing Git repository.' }
            }
            continue
        }
        $top = [IO.Path]::GetFullPath($top)
        if ($seen.ContainsKey($top)) { continue }
        $seen[$top] = $true
        $prefix = [IO.Path]::GetRelativePath($top,$Parent).Replace('\','/')
        if ($prefix -eq '.') { $prefix = '' } else { $prefix += '/' }
        if ($prefix -match '[*?\[\]\r\n]|^\.\.') { throw 'Ambiguous private storage path.' }
        $patterns = [ordered]@{
            'databases/'='databases/buffers/b1.sqlite-wal'
            '.vaw-data-*/'='.vaw-data-pending-test/manifest.json'
            'database-reviews/'='database-reviews/sample/review.json'
            'recovery/bridge-*/'='recovery/bridge-sample/manifest.json'
            'mcp/exports/'='mcp/exports/history.sqlite-journal'
        }
        $missing = @(foreach ($item in $patterns.GetEnumerator()) {
            $probe = $prefix + $item.Value
            & git -C $top check-ignore -q -- $probe
            if ($LASTEXITCODE -eq 1) { '/' + $prefix + $item.Key }
            elseif ($LASTEXITCODE -ne 0) { throw 'Cannot verify Git exclusion.' }
        })
        $tracked = & git -C $top ls-files -- "${prefix}databases" "${prefix}.vaw-data-*" "${prefix}database-reviews" "${prefix}recovery/bridge-*" "${prefix}mcp/exports"
        if ($LASTEXITCODE -or $tracked) { throw 'A private database path is already tracked or inaccessible.' }
        if (!$missing.Count) { continue }
        if (!$Protect) { throw 'Run Protect-Instance.ps1 for this owner before provisioning local data.' }
        $exclude = & git -C $top rev-parse --path-format=absolute --git-path info/exclude
        if ($LASTEXITCODE -or ![IO.Path]::IsPathFullyQualified($exclude)) { throw 'Cannot locate private Git excludes.' }
        for ($entry = [IO.FileInfo]::new($exclude); $null -ne $entry; ) {
            if ($entry.LinkTarget) { throw 'Linked Git exclude path.' }
            if ($entry -is [IO.FileInfo]) { $entry = $entry.Directory } else { $entry = $entry.Parent }
        }
        [IO.File]::AppendAllLines($exclude, [string[]](@('', '# VAW local database state') + $missing))
    }
    if ($Protect) { Confirm-VawPrivateStorage -Parent $Parent }
}

function Confirm-VawPrivateBackup([string]$Destination) {
    $folder = [IO.Path]::GetDirectoryName($Destination)
    $top = & git -C $folder rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE) {
        for ($p = [IO.DirectoryInfo]::new($folder); $null -ne $p; $p = $p.Parent) {
            if (Test-Path -LiteralPath (Join-Path $p.FullName '.git')) { throw 'Cannot check backup exclusion.' }
        }
        return
    }
    $path = [IO.Path]::GetRelativePath([IO.Path]::GetFullPath($top),$Destination).Replace('\','/')
    & git -C $top check-ignore -q -- "$path/"
    if ($LASTEXITCODE) { throw 'A backup inside Git requires a private, excluded directory.' }
}
