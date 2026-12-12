function Get-DeployPinnedFile([string]$Root, [string]$Path, [string]$ExpectedHash) {
    $file = Resolve-VoidAgentContainedPath -Root $Root -RelativePath $Path
    Assert-DeployPath $file
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Required deployment file is missing: '$file'." }
    $hash = Get-VoidAgentFileHash -Path $file
    if ($ExpectedHash -and $hash -cne $ExpectedHash) { throw "Deployment file changed: '$file'." }
    return @{path=$file;sha256=$hash}
}

function Assert-DeployFiles($Files) {
    foreach ($file in $Files) {
        Assert-DeployPath $file.path
        if ((Get-VoidAgentFileHash -Path $file.path) -cne $file.sha256) {
            throw "Deployment evidence changed: '$($file.path)'."
        }
    }
}

function Invoke-DeployHook($Handler, [string]$Phase, [string]$Directory, $Inputs) {
    $resultPath = Join-Path $Directory 'result.json'
    $inputPath = Write-VoidAgentJsonFile -Path (Join-Path $Directory 'request.json') -Value $Inputs
    $logPath = Join-Path $Directory 'handler.log'
    Assert-DeployFiles @($Handler)
    & (Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })) -NoProfile -NonInteractive -File $Handler.path -Phase $Phase -RequestPath $inputPath -ResultPath $resultPath *> $logPath
    if ($LASTEXITCODE -ne 0) { throw "Deployment handler failed in '$Phase'. See '$logPath'." }
    Assert-DeployFiles @($Handler)
    Assert-DeployPath $resultPath
    return (Read-VoidAgentJsonFile -Path $resultPath).Text | ConvertFrom-Json -AsHashtable
}

function Get-DeployWorkspaceSource($Member, $Item, [string]$Directory, [string]$Phase) {
    if ($Phase -eq 'integrated') {
        $commit = $Item.synchronized
        $tree = Invoke-DeployGit $Member.root @('rev-parse',"$commit^{tree}")
    } else {
        $tree = $Item.tree
        $commit = $Item.base
        if ($Item.topic -and !$Item.mergeCommit) {
            $commit = Invoke-DeployGit $Member.root @('-c','user.name=VAW qualification','-c','user.email=vaw@example.invalid',
                '-c','commit.gpgsign=false','commit-tree',$tree,'-p',$Item.base,'-p',$Item.head,'-m','Simulated workspace deployment merge')
        }
    }
    $path = Join-Path $Directory "sources/$($Member.id)"
    Invoke-DeployGit $Member.root @('worktree','add','--detach','--',$path,$commit) | Out-Null
    return @{
        profileId=$Member.id; consumerId=$Member.consumer; dependsOn=@($Member.dependsOn)
        root=$path; commit=$commit; tree=$tree; base=$Item.base; topic=$Item.head
    }
}

function Invoke-DeployQualification([string]$Phase) {
    $directory = Join-Path $deploymentRoot "$Phase-$([Guid]::NewGuid().ToString('N'))"
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    $sources = @(
        foreach ($member in $members) {
            Get-DeployWorkspaceSource $member $state.projects[$member.id] $directory $Phase
        }
    )
    $inputs = @{
        id=$state.id; phase=$Phase; workspaceId=$state.workspaceId; policySha256=$state.policySha256
        baselineGeneration=$state.expectedGeneration; baselineSnapshotId=$state.previousSnapshot
        baseline=$baselinePaths; directory=$directory; sources=$sources
    }
    $result = Invoke-DeployHook $qualificationHandler $Phase $directory $inputs
    if ($result.status -cne 'passed' -or $result.id -cne $state.id -or $result.phase -cne $Phase -or
        @($result.members).Count -ne $members.Count) { throw "The '$Phase' qualification did not pass for the complete batch." }
    $outputs = [ordered]@{}
    $evidence = [System.Collections.Generic.List[object]]::new()
    foreach ($source in $sources) {
        $id = $source.profileId
        if ((Invoke-DeployGit $source.root @('rev-parse','HEAD')) -cne $source.commit -or
            (Invoke-DeployGit $source.root @('status','--porcelain=v1','--untracked-files=all','--ignored=matching'))) {
            throw "Qualification changed the isolated source for '$id'. Use attempt-owned output paths."
        }
        $proofs = @($result.members | Where-Object profileId -CEQ $id)
        if ($proofs.Count -ne 1 -or $proofs[0].commit -cne $source.commit -or $proofs[0].tree -cne $source.tree) {
            throw "Qualification evidence does not identify the exact source for '$id'."
        }
        $proof = $proofs[0]
        $packages = @(foreach ($path in @($proof.package)) { Get-DeployPinnedFile $directory $path })
        if (!$packages.Count) { throw "No package evidence for '$id'." }
        $outputs[$id] = $packages
        foreach ($file in $packages) { $evidence.Add($file) }
        foreach ($kind in 'build','test','compatibility') {
            if (![string]$proof[$kind]) { throw "Missing '$kind' evidence for '$id'." }
            $evidence.Add((Get-DeployPinnedFile $directory $proof[$kind]))
        }
        $expected = @(foreach ($dependency in $source.dependsOn) {
            foreach ($file in $outputs[$dependency]) { $file.sha256 }
        }) | Sort-Object -Unique
        $observed = @($proof.consumedPackageSha256) | Where-Object { $_ } | Sort-Object -Unique
        if (($expected -join ',') -cne ($observed -join ',')) { throw "Consumed packages differ from the qualified dependencies for '$id'." }
    }
    $evidence.Add((Get-DeployPinnedFile $directory 'result.json'))
    $receipt = Write-VoidAgentJsonFile -Path (Join-Path $directory 'qualification.json') -Value @{
        id=$state.id; phase=$Phase; policySha256=$state.policySha256; expectedGeneration=$state.expectedGeneration
        sources=$sources; outputs=$outputs; evidence=$evidence.ToArray()
    }
    $evidence.Add((Get-DeployPinnedFile $directory 'qualification.json'))
    $snapshotId = $null
    if ($Phase -eq 'integrated') {
        if (!$result.candidatePath) { throw 'Integrated qualification must supply a baseline candidate declaration.' }
        $candidateFile = Get-DeployPinnedFile $directory $result.candidatePath
        $candidate = (Read-VoidAgentJsonFile -Path $candidateFile.path).Text | ConvertFrom-Json -AsHashtable
        $candidate.evidence += @{id='workspace-deployment';path=$receipt}
        $declaration = Write-VoidAgentJsonFile -Path (Join-Path $directory 'baseline-candidate.json') -Value $candidate
        $snapshotId = (New-VoidAgentBaselineSnapshot @baselinePaths -CandidatePath $declaration).snapshotId
        if ($snapshotId -ceq $state.previousSnapshot) { throw 'Deployment qualification did not produce a new baseline snapshot.' }
    }
    return @{receipt=$receipt;evidence=$evidence.ToArray();snapshotId=$snapshotId}
}

function Invoke-DeployCutover([string]$Phase) {
    $directory = Join-Path $deploymentRoot "$Phase-$([Guid]::NewGuid().ToString('N'))"
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    $snapshotId = $state.integrated.snapshotId
    $result = Invoke-DeployHook $cutoverHandler $Phase $directory @{
        id=$state.id; snapshotId=$snapshotId; qualificationReceipt=$state.integrated.receipt
        baseline=$baselinePaths; directory=$directory; activationPath=$activationPath
        previousActivationSha256=$state.activationBefore
    }
    if ($result.id -cne $state.id -or $result.snapshotId -cne $snapshotId -or $result.status -cnotin 'deployed','not_applied') {
        throw 'Cutover effects are uncertain. The registered probe must reconcile them.'
    }
    if ($result.status -ceq 'not_applied') { return $result }
    if (!$result.evidence) { throw 'The cutover did not provide verification evidence.' }
    $result.receipt = Get-DeployPinnedFile $directory 'result.json'
    $result.evidence = Get-DeployPinnedFile $directory $result.evidence
    return $result
}
