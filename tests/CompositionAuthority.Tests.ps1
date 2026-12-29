#Requires -Version 7.3
# Supply explicit installed workspace roots to exercise live routing. Never
# register, clone, edit or acquire a missing member from this test.
[CmdletBinding()]
param([string[]]$Root = @(), [switch]$FullInventory)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$runtime = Split-Path -Parent $PSScriptRoot
. (Join-Path $runtime 'src/VoidAgent.Composition/Transaction.ps1')
. (Join-Path $runtime 'src/VoidAgent.Composition/Definition.ps1')
. (Join-Path $runtime 'src/VoidAgent.Composition/Authority.ps1')
. (Join-Path $runtime 'src/VoidAgent.Composition/FreshSources.ps1')
$count = 0
function Assert-Observation([bool]$Pass, [string]$Message) {
    if (!$Pass) { throw $Message }
    $script:count++
}
function Assert-RejectedObservation([scriptblock]$Check, [string]$Pattern) {
    try { $null = & $Check }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        $script:count++
        return
    }
    throw "Expected rejection matching '$Pattern'."
}

Assert-RejectedObservation { Get-CompositionAuthority -Root . -RuntimeRoot $runtime } 'absolute'
Assert-RejectedObservation { Get-CompositionSources -Root . -Definition @{} } 'absolute'
Assert-RejectedObservation { Get-CompositionSources -Root $runtime -Definition @{} -MaxBytes -1 } 'budget'
foreach ($workspace in $Root) {
    $path = (Get-Item -LiteralPath $workspace).FullName
    $first = Get-CompositionAuthority -Root $path -RuntimeRoot $runtime -FullInventory:$FullInventory
    Assert-Observation ($first.Fingerprint -cmatch '^[a-f0-9]{64}$') 'Missing observation fingerprint.'
    Assert-Observation ($first.Packages.Count -eq 2 * $first.Members.Count -and
        $first.Packages.FullInventory -eq [bool]$FullInventory) 'Unexpected package coverage.'
    Assert-Observation ($first.Baseline.ProductQualification -ceq 'not_checked') 'Routing cannot qualify a product.'
    Assert-Observation ($first.Bridge.Invitation -ceq 'not_checked' -and
        $first.Bridge.Owner -ceq $first.ActivationId) 'Unexpected pairing authority.'
    $sources = @(foreach ($member in $first.Members) {
        Assert-Observation ($member.Id -cin $first.Workplace.members.profileId -and
            $first.Documents.Contains($member.Id) -and $member.Id -cin $first.Bridge.PotentialMembers) 'Wrong document or scope owner.'
        Assert-Observation ($member.Root -ceq (Join-Path $path $member.Folder) -and
            $member.Remote -cmatch '^https://[^@?#]+\.git$' -and $member.Commit -cmatch '^[0-9a-f]{40}$') 'Nonportable member.'
        @{id=$member.Id; folder=$member.Folder; commit=$member.Commit; repository=$member.Remote}
    })
    $definition = @{sources=$sources}
    $members = @(Get-CompositionSources -Root $path -Definition $definition)
    Assert-Observation ((ConvertTo-Json -InputObject $members -Compress) -ceq
        (ConvertTo-Json -InputObject $first.Members -Compress)) 'Independent source discovery differs from activation.'
    if ($members.Dirty -contains $true) {
        Assert-RejectedObservation { Get-CompositionSources $path $definition -RequireClean } 'clean checkout'
    } else {
        Assert-Observation (@(Get-CompositionSources $path $definition -RequireClean).Count -eq $members.Count) 'Clean source selection failed.'
    }
    $prior = $sources[0].repository
    $sources[0].repository = 'https://invalid.example/review/different.git'
    Assert-RejectedObservation { Get-CompositionSources $path $definition } 'matching HTTPS origin'
    $sources[0].repository = 'https://user@invalid.example/review/different.git'
    Assert-RejectedObservation { Get-CompositionSources $path $definition } 'credential-free'
    $sources[0].repository = $prior
    $prior = $sources[0].folder
    $sources[0].folder = '../outside'
    Assert-RejectedObservation { Get-CompositionSources $path $definition } 'Invalid source'
    $sources[0].folder = $prior
    Assert-RejectedObservation { Get-CompositionSources $members[0].Root $definition } 'Git-owned'
    if ($sources.Count -gt 1) {
        Assert-RejectedObservation {
            Get-CompositionSources $path @{sources=@($sources | Select-Object -Skip 1)}
        } 'Unexpected Git member'
    }
    $extra = @{id='unavailable'; folder=('Absent-' + [guid]::NewGuid().ToString('N'))
        repository='https://invalid.example/review/missing.git'; commit=('1' * 40)}
    Assert-RejectedObservation {
        Get-CompositionSources $path @{sources=$sources + @($extra)}
    } 'Missing source members'
    $second = Get-CompositionAuthority -Root $path -RuntimeRoot $runtime
    Assert-Observation ($first.Fingerprint -ceq $second.Fingerprint) 'Authority changed during inspection.'
    [pscustomobject]@{Owner=$first.ActivationId; Members=$members.Count; Dirty=@($members | Where-Object Dirty).Count
        Fingerprint=$first.Fingerprint; FullInventory=$first.Packages.FullInventory}
}
[pscustomobject]@{Assertions=$count; InstalledWorkspaces=$Root.Count}
