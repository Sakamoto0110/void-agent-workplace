# Test transport: only the fake repository URL can be translated to a local push.
$arguments = @($args)
if ($arguments -contains 'push' -or $arguments -contains 'ls-remote' -or $arguments -contains 'fetch') {
    $at = [array]::IndexOf($arguments, 'https://github.com/fixture/worktree-contract.git')
    if ($at -lt 0) { throw 'Unexpected network destination in worktree fixture.' }
    if ($arguments -contains 'push' -and (Test-Path -LiteralPath (Join-Path $env:VAW_CLOSURE_FIXTURE 'deny-push'))) {
        Write-Error 'Simulated push rejection.' -ErrorAction Continue
        exit 1
    }
    $arguments[$at] = Join-Path $env:VAW_CLOSURE_FIXTURE 'remote.git'
}
& $env:VAW_CLOSURE_GIT @arguments
exit $LASTEXITCODE
