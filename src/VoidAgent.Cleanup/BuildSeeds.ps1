# A producer supplies its recipe before acquiring a disposable build directory.
# Recipes are data. The platform never executes or replays their command text.
function Save-BuildSeed($SeedPath, $Policy, $Paths, $Project, $Record) {
    if ([string]::IsNullOrWhiteSpace($SeedPath)) { throw 'Register a durable SeedPath before building.' }
    $source = ConvertTo-PlanPath $SeedPath
    Assert-PackageDestination $source $Policy $Paths
    if (![IO.File]::Exists($source)) { throw 'SeedPath must name an existing build seed file.' }
    $directory = Join-Path ([IO.Path]::GetDirectoryName($source)) 'build-seeds'
    $archive = Join-Path $directory "$($Record.artifactId).json"
    Assert-PackageDestination $archive $Policy $Paths
    if ($Record.finalPath -and ((Test-Within $source $Record.finalPath) -or (Test-Within $archive $Record.finalPath))) {
        throw 'Keep the build seed separate from the final package.'
    }
    $stream = [IO.File]::Open($source, 'Open', 'Read', 'Read')
    try {
        if ($stream.Length -gt 1MB) { throw 'Use a compact build seed up to 1 MiB.' }
        $bytes = [byte[]]::new($stream.Length)
        $stream.ReadExactly($bytes)
        $schema = Join-Path $script:InfrastructureRoot 'schemas/platform/build-seed.schema.json'
        $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes).TrimStart([char]0xfeff)
        if (!(Test-Json -Json $text -SchemaFile $schema -ErrorAction SilentlyContinue)) {
            throw 'Invalid build seed. Supply void.build-seed/1 with revision, command, workingDirectory, toolchain and validation.'
        }
        $digest = Get-TextHash $bytes
        $snapshot = [ordered]@{
            contractId='void.build-artifacts/1'; id=$Record.artifactId; by=$Record.by; task=$Record.task
            project=$Project.root; path=$Record.registeredPath; outputKind=$Record.outputKind
            finalPath=$Record.finalPath; temporaryOnly=$Record.temporaryOnly; finishAuthority=$Record.finishAuthority
            source=$source; sha256=$digest; recordedAt=[DateTime]::UtcNow.ToString('o')
            recipe=($text | ConvertFrom-Json -AsHashtable -DateKind String -Depth 32)
        }
        [void][IO.Directory]::CreateDirectory($directory)
        Assert-OutputPath $archive
        Write-NewJsonFile $archive $snapshot
        return [pscustomobject]@{path=$source; sha256=$digest; snapshot=$archive; snapshotSha256=(Get-VoidAgentFileHash $archive)}
    } finally { $stream.Dispose() }
}

function Assert-BuildSeed($Record,$Policy,$Paths) {
    $seed = Get-Prop $Record 'seed'
    if (!$seed -or (Get-Prop $Record 'artifactContract') -cne 'void.build-artifacts/1') {
        throw 'Missing pre-build seed. Historical output cannot be enrolled retroactively.'
    }
    $archive = Join-Path ([IO.Path]::GetDirectoryName($seed.path)) "build-seeds/$($Record.artifactId).json"
    Assert-PackageDestination $archive $Policy $Paths
    Assert-PackageDestination $seed.path $Policy $Paths
    if ($archive -ine $seed.snapshot -or (Get-VoidAgentFileHash $archive) -cne $seed.snapshotSha256 -or
        (Get-VoidAgentFileHash $seed.path) -cne $seed.sha256) { throw 'The registered build seed changed.' }
    $saved = (Read-VoidAgentJsonFile -Path $archive).Value
    if ($saved.contractId -cne 'void.build-artifacts/1' -or $saved.id -cne $Record.artifactId -or
        $saved.source -ine $seed.path -or $saved.sha256 -cne $seed.sha256 -or
        $saved.project -ine $Record.registeredProject -or $saved.path -ine $Record.registeredPath -or
        $saved.by -cne $Record.by -or $saved.task -cne $Record.task -or $saved.outputKind -cne $Record.outputKind -or
        $saved.finalPath -ine $Record.finalPath -or $saved.temporaryOnly -ne $Record.temporaryOnly -or
        $saved.finishAuthority -cne $Record.finishAuthority) { throw 'The registered build seed does not match this output.' }
}
