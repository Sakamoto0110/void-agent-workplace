# Exercise both generations without relying on the presence of local markers.
# Never manipulate the original protected files or their access controls.
$base = "$root\probes-$([guid]::NewGuid().ToString('N').Substring(0,8))"
$report.probes = $base
foreach ($generation in 'prior','candidate') {
    $source = if ($generation -eq 'prior') { 'V:\VAW' } else { "V:\BuildInputs\$CandidateDirectory" }
    $test = "$base\$generation"
    foreach ($name in 'src','scripts','schemas','capabilities') { Copy-Tree "$source\$name" "$test\$name" }
    foreach ($name in 'vaw.ps1','Activate.ps1','version.json') { [IO.File]::Copy("$source\$name","$test\$name") }
    $cli = "$test\vaw.ps1"
    $workspace = "$test\Empty"
    New-Folder $workspace
    $activation = "$workspace\.governance\state\activation.json"
    $response = Invoke-Cli "$test\Activate.ps1" @('-Type','Workspace','-Root',$workspace,'-ActivationId','container','-RegisterOnly')
    if ($response.resolution.installedSelection -or $response.resolution.status -cne 'resolved') {
        throw 'A registered workspace cannot imply a selected generation.'
    }
    $fingerprint = Hash $activation
    if ($generation -eq 'candidate') {
        foreach ($query in @(@('check','-Id','container'),@('check','-WorkspacePath',$workspace))) {
            $result = Invoke-Cli $cli $query 4
            if ($result.status -cne 'inactive' -or $result.checks.installation.status -cne 'workspace_registered' -or
                $result.checks.packages.status -cne 'no_package_selection' -or $result.checks.binding.status -cne 'not_run' -or
                $result.context.activation -ine $activation -or $result.context.identity.id -cne 'container') {
                throw 'A registered-only workspace was interpreted as an installed generation.'
            }
        }
        $report.registration = $result
        Test-Held $cli @('deployment','run','-RepositoryPath',$workspace) 'held|hold|disabled'
    }
    Test-Held $cli @('deploy','run','-ActivationPath',$activation) 'held|hold|disabled'
    Test-Held "$test\scripts\workspace-deployment.ps1" @('-Action','run','-ActivationPath',$activation) 'held|hold|disabled'
    if ((Hash $activation) -cne $fingerprint -or (Test-Path -LiteralPath "$workspace\.governance\state\deployments")) {
        throw 'Rejecting a deployment wrote state.'
    }
    # This synthetic legacy selector is never used to invoke an old package.
    # The reader must restrict the host even when the package is absent.
    $legacy = "$test\Legacy\.governance\state\activation.json"
    Write-Json $legacy @{infrastructureRoot=$test;workplacePath="$test\Legacy";platformVersion='0.16.0.0'}
    Write-Json "$test\installations\installation.json" @{schemaVersion=1;activationPath=$legacy}
    . "$test\src\VoidAgent.Filesystem\Storage.ps1"
    $context = Get-VawGenerationContext $test
    if (!$context.inspectionOnly -or $context.selectedVersion -cne '0.16.0.0') { throw 'Unrestricted legacy selector.' }
    $rejected = $false
    try { Assert-VawWritableGeneration $test } catch { $rejected = $_.Exception.Message -match 'inspection only' }
    if (!$rejected) { throw 'Writes admitted against a legacy selector.' }
    $report[$generation] = @{legacyReadOnly=$true;markerPresent=(Test-Path -LiteralPath "$test\policies\frozen-capabilities\workspace-deployment")}
    if ($report[$generation].markerPresent) { throw 'Marker absence was not exercised.' }
}
