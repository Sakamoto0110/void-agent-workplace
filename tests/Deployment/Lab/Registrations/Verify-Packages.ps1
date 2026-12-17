$resolved = Invoke-VawJson $command @('activation','resolve',$workspaceId)
if ($resolved.status -cne 'resolved' -or $resolved.root -ine "V:\$workspace" -or
    $resolved.infrastructureRoot -ine $runtime -or $resolved.installedSelection -or !$resolved.registered) {
    throw 'The workspace registration must be a private container for independent member packages.'
}
$layout = Invoke-VawJson $activate @('-Type','Workspace','-Root',"V:\$workspace",'-ResolveOnly')
$expected = @($projects.Keys | Where-Object { Test-WorkspaceMember $_ } | ForEach-Object { "V:\$($projects[$_])" })
if (Compare-Object $layout.members.root $expected) { throw 'Unexpected workspace membership.' }
$report.workspaceRegistration = @{status=$resolved.status; installedSelection=$resolved.installedSelection; members=$expected}

function Test-InstalledPackages([string]$Id,[string]$Project,[hashtable]$Receipt) {
    $bindingRoot = "$env:VAW_LAB_PHYSICAL_ROOT\Containment\Child\"
    if (!$Receipt.bindingsPath.StartsWith($bindingRoot,[StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFullPath($Receipt.bindingsPath) -ine $Receipt.bindingsPath) { throw "External binding at $Project." }
    $check = Invoke-VawJson $command @('check','-Id',$Id)
    if ($check.status -cne 'working' -or $check.context.identity.identityState -cne 'verified' -or
        $check.checks.skills.catalogs.Count -ne 2 -or $check.checks.packages.status -cne 'project_setup_receipt') {
        throw "Native check failed for $Id."
    }
    $adapters = [ordered]@{}
    foreach ($agent in 'codex','claude') {
        $adapter = $Receipt.adapters[$agent]
        $directory = "$Project\.governance\state\packages\$agent"
        if ($adapter.status -cne 'validated' -or $adapter.destinationRoot -ine $directory -or
            $adapter.commandPath -ine "$directory\project-binding\vaw.ps1") { throw "Invalid $agent entry for $Id." }
        $manifest = Read-LabJson "$directory\void-package.json"
        $entry = Read-LabJson "$directory\project-binding\runtime.json"
        if ($manifest.agentId -cne $agent -or $manifest.profileId -cne $Id -or $manifest.profileRevision -cne $Receipt.profileRevision -or
            $manifest.platformVersion -cne $version -or $entry.sourceRoot -ine $runtime -or
            $entry.commandRoot -ine "$directory\project-binding" -or $entry.bindingsPath -ine $Receipt.bindingsPath -or
            $entry.profileId -cne $Id -or $entry.platformVersion -cne $version -or
            'worktree-closure' -cin $manifest.capabilities.id -or 'workspace-deployment' -cin $manifest.capabilities.id) {
            throw "Unsafe package for $Id on $agent."
        }
        $catalog = Invoke-VawJson $adapter.commandPath @('skills','list','-RepositoryPath',$Project,'-Json')
        if (!$catalog.complete -or $catalog.agent -cne $agent -or $catalog.profileId -cne $Id -or
            $catalog.profileRevision -cne $Receipt.profileRevision -or $catalog.platformVersion -cne $version -or
            !$catalog.skills.Count -or (Compare-Object $catalog.skills.name $manifest.skills -CaseSensitive) -or
            (Compare-Object $catalog.capabilityIds $manifest.capabilities.id -CaseSensitive)) {
            throw "Catalog mismatch for $Id on $agent."
        }
        foreach ($skill in $catalog.skills) {
            if ($skill.path -ine "$directory\$($skill.name)\SKILL.md") { throw "External skill at $directory." }
        }
        $adapters[$agent] = [ordered]@{
            check=$check.status; manifestSha256=(Get-FileHash -LiteralPath "$directory\void-package.json").Hash
            platform=$catalog.platformVersion; skills=$catalog.skills.name; capabilities=$catalog.capabilityIds
        }
    }
    return $adapters
}
