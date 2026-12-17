function New-WorkspaceSelection([string]$Id,[string]$Edition) {
    $ws = "$root\$Id"
    $definitions = "$ws\.governance"
    $bindings = "$definitions\state\bindings.json"
    $packages = @()
    $files = [ordered]@{}
    $output = "$root\packages\$Edition\$Id"
    foreach ($member in (Read-Json "$definitions\workplaces\$Id\workplace.json").members) {
        foreach ($agent in $agents) {
            $profile = $member.profileId
            $destination = "$output\$profile\$agent"
            $install = @{
                ProfilePath="$runtime\profiles\$profile\profile.json"; Adapter=$agent; DestinationRoot=$destination
                BindingsPath=$bindings; WorkplaceId=$Id; WorkplacesPath="$definitions\workplaces"
            }
            $null = Install-VoidAgentProfileAdapter @install
            $manifest = Read-Json "$destination\void-package.json"
            if ($manifest.profileId -cne $profile -or $manifest.agentId -cne $agent -or
                $manifest.platformVersion -cne '0.17.0.0' -or 'worktree-closure' -cin $manifest.capabilities.id -or
                'workspace-deployment' -cin $manifest.capabilities.id) { throw "Unqualified adapter $destination." }
            $packages += $destination
            $entries = Get-Files $destination
            foreach ($file in $entries.Keys) { $files[$file] = $entries[$file] }
        }
    }
    $inventory = "$output\inventory.json"
    Write-Json $inventory ([ordered]@{ roots=$packages;files=$files })
    $selection = @{
        id=$Id;type='workspace';infrastructureRoot=$runtime;workplaceId=$Id;workplacePath=$ws;bindingsPath=$bindings
        platformVersion='0.17.0.0';profileRevision='2';workplaceRevision='1';artifactEdition=$Edition
        packages=$packages;packageInventoryPath=$inventory;packageInventorySha256=Hash $inventory
    }
    Write-Json "$output\selection.json" $selection
    $report[$Id] = @{packages=$packages.Count;inventory=$selection.packageInventorySha256;edition=$Edition}
}
