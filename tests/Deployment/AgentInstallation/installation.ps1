# Example installation hook for a versioned JSON catalog and a file-backed
# consumer. Production deployments supply their own reviewed installation hook.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$wire = [Text.UTF8Encoding]::new($false, $true)
$message = [Console]::In.ReadToEnd() | ConvertFrom-Json -AsHashtable -Depth 80 -DateKind String
if ($message.contract -cne 'deployment/installation/1' -or $message.scope -cne 'catalog' -or
    $message.governance -cne 'Catalog/.governance' -or $env:GH_TOKEN -or $env:GITHUB_TOKEN) {
    throw 'Unexpected installation or ambient credentials.'
}
$windowsDrive = [IO.Path]::GetPathRoot([Environment]::GetFolderPath('Windows')).TrimEnd([char]'\')
if ($env:SystemDrive -ine $windowsDrive -or
    ![IO.Path]::IsPathFullyQualified([Environment]::GetFolderPath('CommonApplicationData'))) {
    throw 'The isolated installation hook cannot resolve Windows machine folders.'
}
$data = $message.input
$state = 'Catalog/.governance/state/catalog'
$assets = 'Catalog/.governance/state/deployment-assets'

function Resolve-CatalogFile([string]$Name) {
    if ($Name -cnotmatch '^Catalog/[a-zA-Z0-9._/-]+$') { throw 'Invalid catalog path.' }
    $file = $message.root
    foreach ($component in $Name.Split('/')) {
        if ($component -in @('', '.', '..', '.git', '.local') -or $component.EndsWith('.')) { throw 'Unsafe path.' }
        $file = [IO.Path]::Combine($file, $component)
        try {
            if ([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked path.' }
        }
        catch [IO.FileNotFoundException] {}
        catch [IO.DirectoryNotFoundException] {}
    }
    return $file
}
function Read-CatalogFile([string]$Name) {
    return ([IO.File]::ReadAllText((Resolve-CatalogFile $Name), $wire) |
        ConvertFrom-Json -AsHashtable -DateKind String -Depth 80)
}
function Write-CatalogFile([string]$Name, $Value, [switch]$Mutable) {
    $file = Resolve-CatalogFile $Name
    $bytes = $wire.GetBytes((ConvertTo-Json -InputObject $Value -Depth 80 -Compress))
    if (!$Mutable -and [IO.File]::Exists($file)) {
        if ([IO.File]::ReadAllText($file, $wire) -cne $wire.GetString($bytes)) { throw 'Immutable input changed.' }
        return
    }
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    $pending = $file + '.' + [Guid]::NewGuid().ToString('N')
    $handle = [IO.File]::Open($pending, 'CreateNew', 'Write', 'None')
    try { $handle.Write($bytes, 0, $bytes.Length); $handle.Flush($true) }
    finally { $handle.Dispose() }
    [IO.File]::Move($pending, $file, [bool]$Mutable)
}
function Get-CatalogPin([string]$Name) {
    $file = Resolve-CatalogFile $Name
    return @{ path=$Name; sha256=(Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant()
        length=([IO.FileInfo]::new($file)).Length }
}
function Assert-Catalog($Value, [string]$Version) {
    if ($Value.version -cne $Version -or $Value.entries -isnot [array] -or $Value.entries.Count -eq 0) {
        throw 'Unexpected version or empty catalog.'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Value.entries) {
        if ($entry -isnot [string] -or !$entry.Trim() -or !$seen.Add($entry)) { throw 'Invalid catalog entry.' }
    }
}

$result = switch -CaseSensitive ($message.verb) {
    'build' {
        if ($data.member.id -cne 'catalog' -or $data.member.repository -cne 'Catalog' -or
            $data.inputs.Count -ne 0 -or $data.plan.treeSha -cnotmatch '^[a-f0-9]{40}$') {
            throw 'Unexpected build input.'
        }
        $wait = "$state/build-wait.json"
        if ([IO.File]::Exists((Resolve-CatalogFile $wait))) {
            $mode = Read-CatalogFile $wait
            if ($mode -ceq 'candidate' -or $data.phase -ceq 'integrated') {
                $pending = [ordered]@{
                    nonce=$message.nonce; status='BUILD_PENDING'; attempt=$message.attempt
                    requestSha256=$message.requestSha256; member=$data.member.id
                    commit=$data.commit; tree=$data.plan.treeSha
                }
                if ($mode -ceq 'wrong-tree') { $pending.tree = '0' * 40 }
                if ($mode -ceq 'wrong-nonce') { $pending.nonce = '0' * 32 }
                if ($mode -ceq 'empty') { exit 75 }
                [Console]::Out.Write((ConvertTo-Json -InputObject $pending -Compress))
                exit 75
            }
        }
        # Read a blob directly from the pinned tree. The checkout may have pending changes.
        $repo = Resolve-CatalogFile 'Catalog/catalog.json'
        $git = [IO.Path]::Combine($env:ProgramFiles, 'Git', 'cmd', 'git.exe')
        $blob = & $git -C ([IO.Path]::GetDirectoryName($repo)) -c core.fsmonitor=false cat-file blob ($data.plan.treeSha + ':catalog.json')
        if ($LASTEXITCODE) { throw 'Cannot resolve catalog from the selected tree.' }
        $catalog = ($blob -join ' ') | ConvertFrom-Json -AsHashtable -DateKind String
        Assert-Catalog $catalog $data.source.version
        $out = $data.output
        Write-CatalogFile "$out/catalog.json" $catalog
        $asset = Get-CatalogPin "$out/catalog.json"
        $proof = [ordered]@{ commit=$data.commit; tree=$data.plan.treeSha; digest=$asset.sha256; test='catalog-format' }
        Write-CatalogFile "$out/proof.json" $proof
        $build = @{ project='catalog'; sourceSha=$data.commit; tree=$data.plan.treeSha; platform='windows-x64'
            toolchain="PowerShell/$($PSVersionTable.PSVersion)"; configuration='Release'; tests=@('catalog-format')
            evidence=(Get-CatalogPin "$out/proof.json"); artifacts=@($asset); consumed=@{} }
        @{ id='catalog'; version=$data.source.version; commit=$data.commit; tree=$data.plan.treeSha; builds=@($build) }
    }
    'recoverable' {
        (Read-CatalogFile "$state/approved/$($data.identity).json") -ceq $data.identity
    }
    'selected' { Read-CatalogFile "$state/current.json" }
    'barrier' { Read-CatalogFile "$state/closed.json" }
    'set-barrier' {
        Write-CatalogFile "$state/closed.json" $data.closed -Mutable
        $true
    }
    'select' {
        if (!(Read-CatalogFile "$state/closed.json") -or
            (Read-CatalogFile "$state/current.json").generation -ne $data.current.generation -or
            $data.selection.generation -ne $data.current.generation + 1) { throw 'Selection drift.' }
        Write-CatalogFile "$state/approved/$($data.identity).json" $data.identity
        Write-CatalogFile "$state/current.json" $data.selection -Mutable
        $true
    }
    'adopt' {
        if (!(Read-CatalogFile "$state/closed.json") -or $data.consumer.id -cne 'reader' -or
            (Read-CatalogFile "$state/current.json").generation -ne $data.target.generation) { throw 'Adoption drift.' }
        $pin = $data.target.snapshot.packages.catalog.builds[0].artifacts[0]
        if (!$pin.path.StartsWith("$assets/") -or (Get-CatalogPin $pin.path).sha256 -cne $pin.sha256) {
            throw 'Invalid package.'
        }
        Write-CatalogFile "$state/reader.json" ([ordered]@{ generation=$data.target.generation; path=$pin.path }) -Mutable
        $true
    }
    'observe' {
        if ($data.consumer.id -cne 'reader') { throw 'Unexpected consumer.' }
        $reader = Read-CatalogFile "$state/reader.json"
        $pin = Get-CatalogPin $reader.path
        @{ generation=$reader.generation; products=@{ catalog=@{ 'catalog.json'=$pin.sha256 } } }
    }
    'verify' {
        $reader = Read-CatalogFile "$state/reader.json"
        Assert-Catalog (Read-CatalogFile $reader.path) $data.selection.snapshot.packages.catalog.version
        $reader.generation -eq $data.selection.generation
    }
    default { throw 'Unexpected catalog operation.' }
}
[Console]::Out.Write((ConvertTo-Json -InputObject @{ nonce=$message.nonce; result=$result } -Compress -Depth 80))
