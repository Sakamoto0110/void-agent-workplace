$arguments = @($args)
if ($arguments -contains 'push' -or $arguments -contains 'ls-remote' -or $arguments -contains 'fetch') {
    $urls = @($arguments | Where-Object { $_ -cmatch '^https://github\.com/fixture/(engine|consumer)\.git$' })
    if ($urls.Count -ne 1) { throw 'Unexpected deployment fixture network target.' }
    $name = [IO.Path]::GetFileNameWithoutExtension($urls[0])
    $arguments[[array]::IndexOf($arguments,$urls[0])] = Join-Path $env:VAW_DEPLOYMENT_FIXTURE "$name.git"
}
& $env:VAW_DEPLOYMENT_GIT @arguments
exit $LASTEXITCODE
