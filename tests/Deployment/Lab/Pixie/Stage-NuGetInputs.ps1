# Run on the host before provisioning read-only access to BuildInputs.
# Copies only public dependency archives and validates each against NuGet's SHA-512.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WorkspaceRoot,
    [Parameter(Mandatory)][string]$LabRoot,
    [string]$PackageCache = (Join-Path $HOME '.nuget/packages')
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../Containment/Common.ps1')
$LabRoot=Get-LabRoot $LabRoot
function Resolve-PlainPath([string]$Path) {
    $name=[IO.Path]::GetFullPath($Path)
    $item=$name
    while ($item) {
        if ([IO.File]::GetAttributes($item) -band [IO.FileAttributes]::ReparsePoint) {
            throw "Linked input $item"
        }
        $item=[IO.Path]::GetDirectoryName($item)
    }
    return $name
}
$inputs=Get-LabChild $LabRoot (Join-Path $LabRoot 'BuildInputs')
$evidence=Resolve-PlainPath (Join-Path $LabRoot 'Evidence/pixie')
$feed=Join-Path $inputs 'ThirdParty'
$null=[IO.Directory]::CreateDirectory($feed)
$null=Resolve-PlainPath $feed
$files=@('PixieLib/dotnet/PixieLib.Generators','PixieLib/dotnet/PixieLib','PixieEditor/src','PixieInspector/PixieInspector')
$files+=@(foreach ($name in 'views','hosts') {
    foreach ($item in Get-ChildItem -LiteralPath (Join-Path $WorkspaceRoot "PixieInspector/$name") -Directory) {
        if (Test-Path -LiteralPath (Join-Path $item.FullName 'obj/project.assets.json')) {"PixieInspector/$name/$($item.Name)"}
    }
})
$required=@{}
foreach ($directory in $files) {
    $path=Resolve-PlainPath (Join-Path $WorkspaceRoot "$directory/obj/project.assets.json")
    $assets=Get-Content -LiteralPath $path -Raw|ConvertFrom-Json -AsHashtable -Depth 64
    foreach ($key in $assets.libraries.Keys) {
        $lib=$assets.libraries[$key]
        if ($lib.type -ne 'package' -or $key -match '^Pixie') {continue}
        $id=$key.ToLowerInvariant()
        if ($required.Contains($id) -and $required[$id] -cne $lib.sha512) {throw "Conflicting hashes for $key"}
        $required[$id]=$lib.sha512
    }
}
# The net481 test project uses these even when the developer only built the library.
foreach ($id in 'system.memory/4.6.3','system.buffers/4.6.1','system.numerics.vectors/4.6.1','system.runtime.compilerservices.unsafe/6.1.2') {
    if (!$required.Contains($id)) {$required[$id]=$null}
}
$records=foreach ($id in $required.Keys | Sort-Object) {
    if ($id -cnotmatch '^[a-z0-9][a-z0-9._-]*/[0-9][a-z0-9._+-]*$') {throw "Invalid dependency $id"}
    $archive=$id.Replace('/','.')+'.nupkg'
    $source=Resolve-PlainPath (Join-Path $PackageCache "$id/$archive")
    # NuGet records the unsigned content digest separately from the downloaded package digest.
    $meta=Resolve-PlainPath (Join-Path $PackageCache "$id/.nupkg.metadata")
    $contentHash=(Get-Content -LiteralPath $meta -Raw | ConvertFrom-Json).contentHash
    if ($required[$id] -and $required[$id] -cne $contentHash) {throw "Restore metadata differs for $id"}
    $pin=[IO.File]::ReadAllText((Resolve-PlainPath "$source.sha512")).Trim()
    $expected=[Convert]::ToHexString([Convert]::FromBase64String($pin))
    if ((Get-FileHash -LiteralPath $source -Algorithm SHA512).Hash -cne $expected) {throw "Source package changed $id"}
    $target=Join-Path $feed $archive
    if (![IO.Path]::Exists($target)) {[IO.File]::Copy($source,$target,$false)}
    $null=Resolve-PlainPath $target
    if ((Get-FileHash -LiteralPath $target -Algorithm SHA512).Hash -cne $expected) {throw "Feed package changed $id"}
    [ordered]@{package=$id;name=$archive;contentHash=$contentHash;sha512=$pin;sha256=(Get-FileHash -LiteralPath $target).Hash.ToLowerInvariant();bytes=(Get-Item -LiteralPath $target).Length}
}
if (@(Get-ChildItem -LiteralPath $feed -Force).Count -ne $records.Count) {throw 'Unexpected entries in offline feed'}
$manifest=@{schemaVersion=1;files=@($records)}|ConvertTo-Json -Depth 6
foreach ($path in (Join-Path $inputs 'third-party.json'),(Join-Path $evidence 'third-party.json')) {
    if ([IO.Path]::Exists($path)) {
        if ([IO.File]::ReadAllText((Resolve-PlainPath $path)) -cne $manifest) {throw "Previous package list differs at $path"}
    } else {
        [IO.File]::WriteAllText($path,$manifest)
    }
}
"Verified $($records.Count) offline archives"
