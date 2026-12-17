[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LabRoot,
    [Parameter(Mandatory)][ValidateSet('Prepare','Register','Install','Verify')][string]$Action
)
. "$PSScriptRoot\..\Containment\Common.ps1"
. "$PSScriptRoot\Layout.ps1"
$lab = Get-LabRoot $LabRoot
$sid = [Security.Principal.SecurityIdentifier]::new([Vaw.Lab.LabProcess]::Sid((Get-LabIdentity $lab)))
if ([Vaw.Lab.LabProcess]::Device('V:') -ne ('\??\' + $lab)) { throw 'Lab alias mismatch.' }
$runId = [guid]::NewGuid().ToString('N')
$build = Get-LabChild $lab "$lab\BuildInputs"
$evidence = Get-PlainLabPath "$lab\Evidence"
$dir = "$build\Registrations"
$receipt = "$evidence\registrations"
foreach ($folder in $dir,"$dir\Git",$receipt) {
    $null = [IO.Directory]::CreateDirectory($folder)
    $null = Get-PlainLabPath $folder
}
[Vaw.Lab.LabProcess]::CheckGrantTree($dir)
foreach ($name in 'Layout.ps1','Require-Lab.ps1','Prepare-Projects.ps1','Register-Projects.ps1','Git\git.ps1') {
    Copy-Item -LiteralPath "$PSScriptRoot\$name" -Destination "$dir\$name" -Force
}
if ($Action -eq 'Verify') {
    Copy-Item -LiteralPath "$PSScriptRoot\Verify-Packages.ps1" -Destination $dir -Force
}

. "$PSScriptRoot\TemporaryGrant.ps1"

function Invoke-IsolatedRegistration {
    $arguments = @('-NoProfile','-NonInteractive','-File')
    if ($Action -eq 'Prepare') { $arguments += 'V:\BuildInputs\Registrations\Prepare-Projects.ps1' }
    else { $arguments += @('V:\BuildInputs\Registrations\Register-Projects.ps1','-Action',$Action) }
    $result = & "$PSScriptRoot\..\Containment\Invoke-LabProcess.ps1" -LabRoot $lab -WorkingDirectory $dir -FilePath "$build\pwsh\pwsh.exe" -ArgumentList $arguments -PassThru -Environment @{
        PATH="$dir\Git"; VAW_LAB_PHYSICAL_ROOT=$lab
    } -TimeoutSeconds 1800
    $result | ConvertTo-Json -Depth 5 | Out-File -LiteralPath "$receipt\$Action-$runId.json" -NoClobber
    if ($result.ExitCode -ne 0 -or $result.TimedOut -or $result.ContainerSid -ne $sid.Value) {
        throw "Registration step failed. See $receipt\$Action-$runId.json. $($result.StdErr)"
    }
    $details = $result.StdOut | ConvertFrom-Json -AsHashtable
    $details | ConvertTo-Json -Depth 12 | Out-File -LiteralPath "$receipt\$Action-$runId-report.json" -NoClobber
    [pscustomobject]@{ action=$Action; report="$receipt\$Action-$runId-report.json"; elapsedMs=$result.ElapsedMs }
}

switch ($Action) {
    'Register' {
        Invoke-PrivateRegistration @("$lab\VAW\registry") { Invoke-IsolatedRegistration }
    }
    'Install' {
        $targets = @($projects.Values | ForEach-Object { "$lab\$_\.governance\state" })
        Invoke-PrivateRegistration $targets { Invoke-IsolatedRegistration }
    }
    default { Invoke-IsolatedRegistration }
}
