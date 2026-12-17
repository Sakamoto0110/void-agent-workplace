if ($PSScriptRoot -ine 'V:\BuildInputs\Registrations' -or
    $env:USERNAME -cne 'VawLab' -or $env:GIT_ALLOW_PROTOCOL -cne 'file' -or
    $env:GIT_CONFIG_NOSYSTEM -ne '1' -or $env:GIT_TERMINAL_PROMPT -ne '0') {
    throw 'Invoke only via the laboratory AppContainer runner.'
}
foreach ($target in 'V:\BuildInputs\Registrations','V:\VAW','V:\StandaloneProject',
        'V:\PixieEngineWorkspace','V:\PixieEngineWorkspace\PixieEngine_ConsumerTests\sdk-consumer') {
    for ($path=$target; $path; $path=[IO.Path]::GetDirectoryName($path)) {
        if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point at $path." }
    }
}
