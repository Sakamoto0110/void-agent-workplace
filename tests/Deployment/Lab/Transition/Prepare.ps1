function New-PrivateRepository([string]$Path,[string]$Identity) {
    New-Folder "$Path\.git"
    [IO.File]::WriteAllText("$Path\.git\HEAD",'ref: refs/heads/main' + [char]10)
    git -C $Path init --quiet --template=
    if ($LASTEXITCODE) { throw "Failed to initialize $Path." }
    if ($Identity) {
        # A reserved name for the remote identity parser. No network operation.
        git -C $Path remote add origin "git@example.invalid:lab/$Identity.git"
        if ($LASTEXITCODE) { throw "Failed to seed the fixture identity at $Path." }
    }
}
$prior = Read-Json "$PSScriptRoot\prior.json"
foreach ($name in $prior.files.Keys) {
    $relative = $name.Replace('/','\')
    $file = "V:\VAW\$relative"
    Assert-Plain $file
    if ((Hash $file) -ine $prior.files[$name]) { throw "Unexpected prior runtime at $file." }
    $destination = "$runtime\$relative"
    New-Folder ([IO.Path]::GetDirectoryName($destination))
    [IO.File]::Copy($file,$destination)
}
$report.priorCommit = $prior.revision
. "$PSScriptRoot\Baseline.ps1"
. "$PSScriptRoot\Packages.ps1"
Import-Module "$runtime\src\VoidAgent.Workplace\VoidAgent.Workplace.psm1" -Force
Import-Module "$runtime\src\VoidAgent.Adapters\VoidAgent.Adapters.psm1" -Force
$registrations = [ordered]@{}
foreach ($id in $workspaceIds) {
    $ws = "$root\$id"
    $definitions = "$ws\.governance"
    New-PrivateRepository $definitions ''
    $members = @(foreach ($n in 1..4) {
        $profileId = "$id-p$n"
        $project = "$ws\$profileId"
        New-PrivateRepository $project $profileId
        foreach ($part in 'profile','composition','adapter-registry') {
            $data = Read-Json "$runtime\profiles\local-project\$part.json"
            if ($part -eq 'profile') {
                $data.id = $profileId
                $data.displayName = $profileId
                $data.allowLocalBinding = $false
                $data.acceptedRemoteIdentities = @("remote:example.invalid/lab/$profileId")
            } else { $data.profileId = $profileId }
            Write-Json "$runtime\profiles\$profileId\$part.json" $data
            Write-Json "$definitions\profiles\$profileId\$part.json" $data
        }
        Write-Json "$project\.governance\profile.json" @{schemaVersion=1;id=$profileId;profileId=$profileId;infrastructureRoot=$runtime}
        $locator = "$project\.governance\state\activation.json"
        Write-Json $locator @{schemaVersion=1;id=$profileId;type='project';kind='locator';projectPath=$project;infrastructureRoot=$runtime}
        $registrations[$profileId] = @{type='project';activationPath=$locator}
        @{profileId=$profileId;remoteName='origin'}
    })
    Write-Json "$definitions\workplaces\$id\workplace.json" @{
        schemaVersion=1;id=$id;revision='1';displayName=$id;platformVersion='0.17.0.0';profileRevision='2';members=$members
    }
    New-Folder "$definitions\state"
    $options = @{
        WorkplacePath=$ws;WorkplaceId=$id;WorkplaceRevision='1';BindingsPath="$definitions\state\bindings.json"
        ProfilesPath="$definitions\profiles";WorkplacesPath="$definitions\workplaces"
    }
    $registered = Register-VoidAgentWorkplaceBinding @options
    if ($registered.status -cne 'registered') { throw ($registered | ConvertTo-Json -Depth 5) }
    New-WorkspaceSelection $id 'prior'
    $activation = "$definitions\state\activation.json"
    [IO.File]::Copy("$root\packages\prior\$id\selection.json",$activation)
    $registrations[$id] = @{type='workspace';activationPath=$activation}
}
# Retain real installed 0.17 packages from the private rehearsal. Remap
# only their absolute laboratory paths, leaving executables byte-identical.
foreach ($id in $soloIds) {
    $source = if ($id -eq $soloIds[0]) { 'V:\StandaloneProject' } else { 'V:\PixieEngineWorkspace\PixieEngine_ConsumerTests\sdk-consumer' }
    $project = "$root\$id"
    New-PrivateRepository $project ''
    Copy-Tree "V:\VAW\profiles\$id" "$runtime\profiles\$id"
    $state = "$project\.governance\state"
    Copy-Tree "$source\.governance\state\packages" "$state\packages"
    foreach ($item in 'profile.json','state\activation.json','state\project-setup.json') {
        [IO.File]::Copy("$source\.governance\$item","$project\.governance\$item")
    }
    $metadata = @("$project\.governance\profile.json","$state\activation.json","$state\project-setup.json")
    foreach ($agent in $agents) { $metadata += "$state\packages\$agent\project-binding\runtime.json" }
    foreach ($file in $metadata) {
        $text = [IO.File]::ReadAllText($file).Replace('V:\\VAW',$runtime.Replace('\','\\')).Replace(
            $source.Replace('\','\\'),$project.Replace('\','\\'))
        [IO.File]::WriteAllText($file,$text)
    }
    $registrations[$id] = @{type='project';activationPath="$state\activation.json"}
}
Write-Json "$runtime\registry\activations.json" @{schemaVersion=1;activations=$registrations}
Write-Json "$runtime\installations\installation.json" @{schemaVersion=1;activationPath=$registrations.first.activationPath}
$report.registrations = $registrations.Count
