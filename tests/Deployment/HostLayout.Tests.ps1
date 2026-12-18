# Exercise local host selection only. Both single-file builds must be from HEAD.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Executable,
      [Parameter(Mandatory)][string]$AlternateExecutable)
$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$revision=git -C $source rev-parse HEAD
function Digest([string]$Path) { (Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant() }
function Expect-Rejection([scriptblock]$Action,[string]$Message) {
    try { & $Action } catch { if ($_.Exception.Message -notlike "*$Message*") {throw}; return }
    throw "Expected rejection: $Message"
}
$first=@{Executable=$Executable; Revision=$revision; Sha256=(Digest $Executable)}
$second=@{Executable=$AlternateExecutable; Revision=$revision; Sha256=(Digest $AlternateExecutable)}
if ($first.Sha256 -eq $second.Sha256) { throw 'Supply two distinct builds.' }
foreach ($legacy in $false,$true) {
    $runtime=[IO.Directory]::CreateTempSubdirectory('vaw-host-layout-').FullName
    try {
        # Use only the local Git object store. No remote or customer runtime is selected.
        git init --bare -q $runtime
        if ($LASTEXITCODE) {throw 'Test repository initialization failed.'}
        git -C $runtime fetch -q --no-tags --depth=1 $source $revision
        if ($LASTEXITCODE) {throw 'Local test revision missing.'}
        git -C $runtime update-ref HEAD $revision
        if ($LASTEXITCODE) {throw 'Test revision not selected.'}
        $ops=[IO.Directory]::CreateDirectory("$runtime\operations").FullName
        foreach ($name in 'Install-DeploymentHost.ps1','deployment-host.ps1') {
            Copy-Item -LiteralPath "$source\operations\$name" -Destination $ops
        }
        . "$ops\deployment-host.ps1"
        $install="$ops\Install-DeploymentHost.ps1"
        $dir="$runtime\tools\vaw\deployment\win-x64"
        $file='Vaw.Deployment.Agent.exe'
        $record="$runtime\registry\deployment-host\current.json"
        $previous="$runtime\recovery\deployment-host\previous"
        if ($legacy) {
            [void][IO.Directory]::CreateDirectory("$dir\$revision")
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $record))
            Copy-Item -LiteralPath $AlternateExecutable -Destination "$dir\$revision\$file"
            $pin=@{schemaVersion=1;revision=$revision;sha256=$second.Sha256}
            [IO.File]::WriteAllText($record,($pin|ConvertTo-Json -Compress))
            $original=Digest $record
            $null=& $install @first -PreviousSelectorSha256 $original
            if ((Digest "$previous\current.json") -cne $original -or
                (Digest "$previous\$file") -cne $second.Sha256) {throw 'Legacy pair lost.'}
        } else {
            $null=& $install @first
            if (Test-Path -LiteralPath $previous) {throw 'Unexpected initial backup.'}
        }
        $original=Digest $record
        $null=& $install @first
        Expect-Rejection { & $install @second -PreviousSelectorSha256 ('0'*64) } 'Review the prior selector'
        if ((Digest $record) -cne $original) {throw 'Stale review changed the selector.'}
        $null=& $install @second -PreviousSelectorSha256 $original
        if ((Get-VawDeploymentHost $runtime) -cne "$dir\$file" -or
            (Digest "$dir\$file") -cne $second.Sha256 -or
            (Digest "$previous\$file") -cne $first.Sha256 -or
            (Digest "$previous\current.json") -cne $original -or
            @(Get-ChildItem -LiteralPath "$runtime\recovery\deployment-host" -Force).Count -ne 1) {
            throw 'Installed or recovery pair changed.'
        }
        $pin=Get-Content -LiteralPath $record -Raw | ConvertFrom-Json
        $pin.revision='0'*40
        [IO.File]::WriteAllText($record,($pin|ConvertTo-Json -Compress))
        Expect-Rejection { Get-VawDeploymentHost $runtime } 'revision changed'
        [IO.File]::WriteAllText("$dir\$file",'tampered')
        Expect-Rejection { Get-VawDeploymentHost $runtime } 'Agent host changed'
        "PASS legacy=$legacy, install, repeat, stale selection, rotation, revision and SHA-256"
    } finally {
        $temp=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
        $resolved=(Resolve-Path -LiteralPath $runtime).ProviderPath
        if ($resolved -ceq $runtime -and (Split-Path -Parent $resolved) -eq $temp -and
            (Split-Path -Leaf $resolved) -like 'vaw-host-layout-*' -and
            !((Get-Item -LiteralPath $resolved).Attributes -band [IO.FileAttributes]::ReparsePoint) -and
            !(Get-ChildItem -LiteralPath $resolved -Force -Recurse -Attributes ReparsePoint)) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
