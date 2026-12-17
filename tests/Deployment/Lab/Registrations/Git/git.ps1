# Git for Windows canonicalizes the laboratory's drive mapping. Return the
# equivalent path spelling that the AppContainer can enumerate on V:.
$realGit = Join-Path $env:ProgramFiles 'Git\cmd\git.exe'
if ($env:USERNAME -cne 'VawLab' -or $env:GIT_ALLOW_PROTOCOL -cne 'file' -or !$env:VAW_LAB_PHYSICAL_ROOT) {
    throw 'The path adapter requires an isolated lab process.'
}
if ('rev-parse' -in $args -and ('--show-toplevel' -in $args -or '--absolute-git-dir' -in $args -or '--git-path' -in $args)) {
    $prefix = [IO.Path]::TrimEndingDirectorySeparator($env:VAW_LAB_PHYSICAL_ROOT) + '\'
    $lines = & $realGit @args
    $code = $LASTEXITCODE
    foreach ($line in $lines) {
        if ($line.Replace('/','\').StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {
            'V:/' + $line.Substring($prefix.Length).Replace('\','/')
        } else { $line }
    }
    exit $code
}
& $realGit @args
exit $LASTEXITCODE
