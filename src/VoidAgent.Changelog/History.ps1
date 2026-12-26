#Requires -Version 7.3

function Get-VawChangelogHistory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Repository,
        [string]$From,
        [ValidateNotNullOrEmpty()][string]$To = 'HEAD'
    )
    $root = (Get-Item -LiteralPath $Repository -Force -ErrorAction Stop).FullName
    $oid = '[0-9a-f]{40}(?:[0-9a-f]{24})?'

    # Preserve the NUL-framed Git records and unusual path names. Never let a
    # caller's Git environment redirect this read to a different repository.
    function Read-HistoryGit([string[]]$Arguments) {
        $start = [Diagnostics.ProcessStartInfo]::new('git')
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $start.RedirectStandardError = $true
        $start.StandardOutputEncoding = [Text.Encoding]::UTF8
        foreach ($key in 'GIT_DIR','GIT_COMMON_DIR','GIT_WORK_TREE','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY',
                         'GIT_ALTERNATE_OBJECT_DIRECTORIES','GIT_SHALLOW_FILE','GIT_NAMESPACE') {
            $null = $start.Environment.Remove($key)
        }
        $start.Environment['GIT_ALLOW_PROTOCOL'] = ''
        foreach ($arg in @('--no-optional-locks','--no-lazy-fetch','--no-replace-objects','-C',$root,
                '-c','core.fsmonitor=false','-c','core.warnAmbiguousRefs=true') + $Arguments) {
            $start.ArgumentList.Add($arg)
        }
        $process = [Diagnostics.Process]::Start($start)
        try {
            $errors = $process.StandardError.ReadToEndAsync()
            $data = $process.StandardOutput.ReadToEnd()
            $process.WaitForExit()
            if ($process.ExitCode -or $errors.GetAwaiter().GetResult().Length) {
                throw "Cannot verify local changelog history with git $($Arguments[0])."
            }
            return $data
        } finally { $process.Dispose() }
    }

    function Resolve-HistoryCommit([string]$Revision) {
        if ($Revision.StartsWith('-') -or !$Revision.Trim()) { throw 'Expected a Git revision.' }
        $sha = (Read-HistoryGit @('rev-parse','--verify','--end-of-options',"$Revision^{commit}")).TrimEnd()
        if ($sha -cnotmatch "^$oid$") { throw 'Expected a single commit.' }
        return $sha
    }

    $info = (Read-HistoryGit @('rev-parse','--show-toplevel','--is-shallow-repository')).TrimEnd() -split '\r?\n'
    if ($info.Count -ne 2 -or $info[1] -cne 'false' -or
        [IO.Path]::GetFullPath($info[0]) -cne [IO.Path]::TrimEndingDirectorySeparator($root)) {
        throw 'Expected a non-shallow Git checkout root.'
    }
    $head = Resolve-HistoryCommit $To
    $base = $null
    $range = $head
    if ($From) {
        $base = Resolve-HistoryCommit $From
        $null = Read-HistoryGit @('merge-base','--is-ancestor',$base,$head)
        $range = "$base..$head"
    }

    # One walk includes all parents. Merge path lists use the first parent.
    # Empty fields separate records because a valid path is never empty.
    $raw = Read-HistoryGit @('log','--reverse','--topo-order','--root','--diff-merges=first-parent',
        '--no-renames','--no-textconv','--no-ext-diff','--no-notes','--no-show-signature','--no-color',
        '--no-decorate','--encoding=UTF-8','--format=format:%x00%H%x00%s%x00%b%x00','--name-only','-z',$range,'--')
    $fields = $raw.Split([char]0)
    $commits = @(for ($i = 0; $i -lt $fields.Length;) {
        if (!$fields[$i]) { $i++; continue }
        $hash = $fields[$i++]
        if ($hash -cnotmatch "^$oid$" -or $i + 1 -ge $fields.Length) { throw 'Invalid Git log framing.' }
        $subject = $fields[$i++]
        $body = $fields[$i++]
        $revert = $null
        if ($body -cmatch "(?m)^This reverts commit ($oid)(?:\.|, reversing)\r?$") { $revert = $Matches[1] }
        $paths = @(while ($i -lt $fields.Length -and $fields[$i]) {
            $fields[$i++]
        })
        if ($paths.Count) { $paths[0] = $paths[0] -replace '^\r?\n', '' }
        [pscustomobject]@{ hash = $hash; subject = $subject; paths = $paths; revertHint = $revert }
    })
    [pscustomobject]@{ base = $base; head = $head; commits = $commits }
}
