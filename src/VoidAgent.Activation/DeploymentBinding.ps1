# Installation ownership is local metadata. It never authorizes a hosted request.
function New-VoidAgentDeploymentBinding {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InfrastructureRoot,
          [Parameter(Mandatory)][string]$Id,
          [Parameter(Mandatory)][object[]]$Catalog)
    if ($Id -cnotmatch $idPattern) { throw 'Invalid deployment owner.' }
    $vaw = Get-ActivationPath $InfrastructureRoot
    $owners = @($Catalog | Where-Object id -CEQ $Id)
    if ($owners.Count -ne 1) { throw 'Expected one registered deployment owner.' }
    $owner = $owners[0]
    if ($owner.status -cne 'resolved' -or !$owner.registered -or $owner['ownerId'] -or
        $owner.type -cnotin 'workspace','project' -or !$owner.infrastructureRoot.Equals($vaw,$pathComparison)) {
        throw 'Only a resolved installation owner can be bound.'
    }
    $rows = if ($owner.type -ceq 'workspace') {
        $Catalog | Where-Object { $_['ownerId'] -ceq $Id }
    } else { $owner }
    $members = @(foreach ($entry in ($rows | Sort-Object id -CaseSensitive)) {
        if ($entry.status -cne 'resolved' -or $entry.type -cne 'project' -or
            $entry.id -cnotmatch $idPattern -or $entry['profileId'] -cnotmatch $idPattern -or
            ($owner.type -ceq 'workspace' -and !$entry.ownerRoot.Equals($owner.root,$pathComparison))) {
            throw 'The deployment membership is unresolved.'
        }
        [ordered]@{id=$entry.id;profileId=$entry.profileId;root=$entry.root}
    })
    if (!$members.Count -or @($members.id | Sort-Object -Unique).Count -ne $members.Count -or
        @($members.root | Sort-Object -Unique).Count -ne $members.Count) {
        throw 'The installation has missing or ambiguous deployment members.'
    }
    [ordered]@{
        contract='deployment/local/1'; runtimeRoot=$vaw; ownerId=$Id; mode=$owner.type
        root=$owner.root; members=$members
    }
}

function Get-VoidAgentDeploymentBinding {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InfrastructureRoot,
          [Parameter(Mandatory)][string]$Path,
          [object[]]$Catalog)
    $unbound = @{state='unbound'}
    try {
        $vaw = Get-ActivationPath $InfrastructureRoot
        $directory = Join-Path $vaw 'registry/deployment'
        if (![IO.Directory]::Exists($directory)) { return $unbound }
        $null = Get-ActivationPath $directory
        $root = Get-ActivationPath $Path
        if (!$PSBoundParameters.ContainsKey('Catalog')) {
            $Catalog = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $vaw -Path $root)
        }
        $match = @($Catalog | Where-Object { $_['root'] -and $_.root.Equals($root,$pathComparison) })
        if (!$match.Count) { return $unbound }
        if ($match.Count -ne 1 -or $match[0].status -cne 'resolved') { throw 'Unresolved registration.' }
        $target = $match[0]
        $id = if ($target['ownerId']) { $target.ownerId } else { $target.id }
        if ($id -cnotmatch $idPattern) { throw 'Invalid deployment ID.' }
        $file = Join-Path $directory "$id.json"
        if (![IO.File]::Exists($file)) { return $unbound }
        $null = Get-ActivationPath $file
        if ([IO.FileInfo]::new($file).Length -gt 1048576) { throw 'Oversized local binding.' }
        if ($target['ownerId'] -and !$PSBoundParameters.ContainsKey('Catalog')) {
            # A filtered catalog for a member omits its siblings.
            $Catalog = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $vaw -Path $target.ownerRoot)
        }
        $expected = New-VoidAgentDeploymentBinding -InfrastructureRoot $vaw -Id $id -Catalog $Catalog
        $saved = Read-ActivationMap $file
        if (($saved | ConvertTo-Json -Depth 8 -Compress) -cne ($expected | ConvertTo-Json -Depth 8 -Compress)) {
            throw 'Local deployment binding changed.'
        }
        if ($target['ownerId'] -and $target.id -cnotin $expected.members.id) { throw 'Member no longer belongs to the owner.' }
        return [ordered]@{state='bound';ownerId=$id;mode=$expected.mode;members=@($expected.members.id)}
    } catch {
        return @{state='stale'}
    }
}
