# Shared by the portable publisher and the Windows PowerShell 5.1 bootstrap.
$VawShellArchive = 'PowerShell-7.6.9-win-x64.zip'
$VawShellHash = 'CE7484804C0F0AD4DDA10C958E71ACDAF7EEBFB22505C1B480F89E0E9F1DA94D'
$VawShellUrl = "https://github.com/PowerShell/PowerShell/releases/download/v7.6.9/$VawShellArchive"

function Get-VawVerifiedArchive($Directory, $Name, $Url, $Digest, $Algorithm, $Provided) {
    if ($Provided) {
        $file = (Get-Item -LiteralPath $Provided).FullName
    } else {
        $file = Join-Path $Directory $Name
        if (![IO.File]::Exists($file)) {
            [IO.Directory]::CreateDirectory($Directory) | Out-Null
            $download = Join-Path $Directory ([Guid]::NewGuid().ToString('N') + '.tmp')
            try {
                Write-Host "Downloading $Name ..."
                $ProgressPreference = 'SilentlyContinue'
                Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $download
                if ((Get-FileHash -LiteralPath $download -Algorithm $Algorithm).Hash -ine $Digest) {
                    throw "Downloaded $Name failed $Algorithm verification."
                }
                [IO.File]::Move($download, $file)
            } finally { [IO.File]::Delete($download) }
        }
    }
    if ((Get-FileHash -LiteralPath $file -Algorithm $Algorithm).Hash -ine $Digest) {
        throw "Archive '$file' failed $Algorithm verification."
    }
    $file
}

function Assert-VawLocalPath([string]$Path) {
    for ($part = [IO.Path]::GetFullPath($Path); $part; $part = [IO.Path]::GetDirectoryName($part)) {
        try { $attributes = [IO.File]::GetAttributes($part) }
        catch [IO.FileNotFoundException] { continue }
        catch [IO.DirectoryNotFoundException] { continue }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked tooling path: $part" }
    }
}

function Get-VawToolFiles([string]$Directory) {
    foreach ($item in Get-ChildItem -LiteralPath $Directory -Force) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked tool entry: $($item.FullName)" }
        if ($item.PSIsContainer) { Get-VawToolFiles $item.FullName }
        else { $item.FullName }
    }
}

function Assert-VawPortableShell([string]$Directory) {
    # Pin the extracted release too. A matching pwsh.exe alone cannot authenticate its libraries.
    Assert-VawLocalPath $Directory
    [string[]]$names = @(Get-VawToolFiles $Directory | ForEach-Object { $_.Substring($Directory.Length + 1) })
    [Array]::Sort($names, [StringComparer]::Ordinal)
    $listing = foreach ($name in $names) {
        (Get-FileHash -LiteralPath (Join-Path $Directory $name) -Algorithm SHA256).Hash + '  ' + $name
    }
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($listing -join [char]10))
        $digest = [BitConverter]::ToString($hash.ComputeHash($bytes)).Replace('-', '')
    } finally { $hash.Dispose() }
    if ($digest -cne '70FC39F5EEBBB0FDFFD94F54A86FCA1498EF36CC9269B6B14C53B3B1C1E4864A') {
        throw "Unexpected PowerShell distribution at '$Directory'. Inspect it before rebuilding."
    }
}

function Select-VawBuildSdk($Root, $Work, $Archive) {
    # The caller runs dotnet from Work so a newer machine SDK cannot override this selection.
    $version = '10.0.405'
    $name = "dotnet-sdk-$version-win-x64.zip"
    $url = "https://builds.dotnet.microsoft.com/dotnet/Sdk/$version/$name"
    $sha512 = '0f6f74b00a3a610520f722ae54ef00fdd5039df797eae23f42ed705a0d7d156759ca4aedbf888f5039d60d75e9a547e330e03e3f73a567a06c519fb09237c282'
    $base = Join-Path $Root 'tools/vaw/dotnet'
    $destination = Join-Path $base $version
    Assert-VawLocalPath $destination
    $sdk = $null
    $candidates = @((Join-Path $destination 'dotnet.exe'))
    if (!$Archive) {
        $candidates += Join-Path $base '10.0.403/dotnet.exe'
        $candidates += (Get-Command dotnet.exe -CommandType Application -ErrorAction SilentlyContinue).Source
    }
    foreach ($candidate in $candidates) {
        if (!$candidate -or ![IO.File]::Exists($candidate)) { continue }
        if ($candidate.StartsWith("$base\", [StringComparison]::OrdinalIgnoreCase)) { Assert-VawLocalPath $candidate }
        try {
            $available = & $candidate --list-sdks
            if ($LASTEXITCODE) { throw "dotnet exited with $LASTEXITCODE" }
        } catch {
            Write-Warning "Could not list SDKs using '$candidate'. $_"
            continue
        }
        $sdk = $available | ForEach-Object {
            if ($_ -match '^(10\.0\.\d+) \[') { [Version]$Matches[1] }
        } | Sort-Object -Descending | Select-Object -First 1
        if ($sdk) { $directory = [IO.Path]::GetDirectoryName($candidate); break }
    }
    if (!$sdk) {
        if (Test-Path -LiteralPath $destination) { throw "Inspect the incomplete SDK at '$destination'." }
        $zip = Get-VawVerifiedArchive $Work $name $url $sha512 SHA512 $Archive
        $unpacked = Join-Path $Work 'sdk'
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, $unpacked)
        [IO.Directory]::CreateDirectory($base) | Out-Null
        [IO.Directory]::Move($unpacked, $destination)
        $directory = $destination
        $sdk = $version
    }
    $env:DOTNET_ROOT = $directory
    $env:PATH = "$directory;$env:PATH"
    $env:DOTNET_NOLOGO = '1'
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $env:DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE = '1'
    @{sdk = @{version = "$sdk"; rollForward = 'disable'}} | ConvertTo-Json | Set-Content -LiteralPath "$Work/global.json"
    $actual = & dotnet --version
    if ($LASTEXITCODE -or $actual -cne "$sdk") { throw "Expected .NET SDK $sdk, got '$actual'." }
    Write-Host "Using .NET SDK $actual in $directory"
}
