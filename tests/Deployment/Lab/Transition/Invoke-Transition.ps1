[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LabRoot,
    [ValidateSet('CandidateVAW','FinalVAW','ReviewedVAW')][string]$CandidateDirectory='CandidateVAW',
    [ValidatePattern('^[a-f0-9]{12}$')][string]$RunId=([guid]::NewGuid().ToString('N').Substring(0,12)),
    [ValidateSet('Prepare','Before','Interrupt','Resume','Upgrade','Candidate','Refresh','Return','After','Locator','All')][string]$Stage='All'
)
. "$PSScriptRoot\..\Containment\Common.ps1"
$lab = Get-LabRoot $LabRoot
$sid = [Security.Principal.SecurityIdentifier]::new([Vaw.Lab.LabProcess]::Sid((Get-LabIdentity $lab)))
if ([Vaw.Lab.LabProcess]::Device('V:') -ne ('\??\' + $lab)) { throw 'The lab drive is missing.' }
$base = Get-LabChild $lab "$lab\BuildInputs"
$source = Get-LabChild $lab "$base\$CandidateDirectory"
[Vaw.Lab.LabProcess]::CheckGrantTree($source)
$evidence = Get-PlainLabPath "$lab\Evidence"
$runner = if ($CandidateDirectory -eq 'ReviewedVAW') { 'ReviewedTransition' } else { 'Transition' }
$dir = "$base\$runner"
$report = "$evidence\compatibility"
foreach ($folder in $dir,"$dir\Git",$report) {
    [void][IO.Directory]::CreateDirectory($folder)
    [void](Get-PlainLabPath $folder)
}
[Vaw.Lab.LabProcess]::CheckGrantTree($dir)
Copy-Item -LiteralPath "$evidence\lab-runtime-inventory.json" -Destination "$dir\prior.json" -Force
Copy-Item -LiteralPath "$PSScriptRoot\..\Registrations\Git\git.ps1" -Destination "$dir\Git" -Force
foreach ($file in Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File) {
    if ($file.Name -notin 'Invoke-Transition.ps1','Test-TransitionEvidence.ps1') {
        Copy-Item -LiteralPath $file.FullName -Destination $dir -Force
    }
}
$stages = if ($Stage -eq 'All') { @('Prepare','Before','Interrupt','Resume','Upgrade','Candidate','Refresh','Return','After','Locator') } else { @($Stage) }
function Invoke-Step {
    & "$PSScriptRoot\..\Containment\Invoke-LabProcess.ps1" -LabRoot $lab -WorkingDirectory $dir -FilePath "$base\pwsh\pwsh.exe" -ArgumentList @(
        '-NoProfile','-NonInteractive','-File',"V:\BuildInputs\$runner\Step.ps1",'-RunId',$RunId,'-Stage',$step,
        '-CandidateDirectory',$CandidateDirectory
    ) -PassThru -Environment @{PATH="$dir\Git"; VAW_LAB_PHYSICAL_ROOT=$lab} -TimeoutSeconds 1800
}
foreach ($step in $stages) {
    $result = if ($step -eq 'Prepare') {
        . "$PSScriptRoot\..\Registrations\TemporaryGrant.ps1"
        $receipt = $report
        $folder = "$(Get-LabChild $lab "$lab\Recovery")\tr-$RunId"
        if ([IO.Path]::Exists($folder)) { throw 'A new transition requires a fresh ID.' }
        $targets = @("$folder\first\.governance\state","$folder\second\.governance\state")
        foreach ($path in $targets) { [void][IO.Directory]::CreateDirectory($path) }
        Invoke-PrivateRegistration $targets { Invoke-Step }
    } else { Invoke-Step }
    $file = "$report\$RunId-$step-$([guid]::NewGuid().ToString('N')).json"
    $result | ConvertTo-Json -Depth 4 | Out-File -LiteralPath $file -NoClobber
    $expectedExit = if ($step -eq 'Interrupt') { 73 } else { 0 }
    if ($result.ExitCode -ne $expectedExit -or $result.TimedOut -or $result.ContainerSid -ne $sid.Value) {
        throw "Transition $step failed. See $file. $($result.StdErr)"
    }
    $details = $result.StdOut | ConvertFrom-Json -AsHashtable -Depth 40
    if ($details.runId -cne $RunId -or $details.stage -cne $step) { throw "Unexpected transition response at $file." }
    $details | ConvertTo-Json -Depth 40 | Out-File -LiteralPath ($file -replace '\.json$','-report.json') -NoClobber
    [pscustomobject]@{runId=$RunId;stage=$step;elapsedMs=$result.ElapsedMs;evidence=$file}
}
if ($Stage -eq 'All') {
    & "$PSScriptRoot\Test-TransitionEvidence.ps1" -LabRoot $lab -RunId $RunId -CandidateDirectory $CandidateDirectory
}
