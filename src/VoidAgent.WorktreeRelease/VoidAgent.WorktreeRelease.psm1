Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Filesystem/VoidAgent.Filesystem.psm1')
$pathComparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }

function Assert-ReleasePath([string]$Path) {
    if (![IO.Path]::IsPathFullyQualified($Path)) { throw 'Worktree release requires absolute paths.' }
    for ($part = [IO.DirectoryInfo]::new($Path); $part; $part = $part.Parent) {
        $item = Get-Item -LiteralPath $part.FullName -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Worktree release cannot use a symbolic link or junction: '$($part.FullName)'."
        }
    }
}

function Invoke-ReleaseGit([string]$Root, [string[]]$Arguments) {
    $output = & git --no-optional-locks --no-lazy-fetch --no-replace-objects -C $Root `
        -c core.fsmonitor=false -c core.untrackedCache=false @Arguments 2>&1
    if ($LASTEXITCODE -ne 0 -or @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }).Count) {
        throw "Git $($Arguments[0]) could not verify or complete the operation in '$Root': $($output -join ' ')"
    }
    $output
}

function Get-ReleaseWorktrees([string]$Repository) {
    $inventory = (Invoke-ReleaseGit $Repository @('worktree','list','--porcelain','-z')) -join "`n"
    if (!$inventory.EndsWith("`0`0")) { throw 'The Git worktree inventory is incomplete.' }
    foreach ($record in $inventory.Split("`0`0", [StringSplitOptions]::RemoveEmptyEntries)) {
        $fields = $record.Split([char]0)
        if (!$fields[0].StartsWith('worktree ', [StringComparison]::Ordinal)) { throw 'Invalid Git worktree inventory.' }
        $branch = $fields | Where-Object { $_.StartsWith('branch ', [StringComparison]::Ordinal) }
        @{
            path = [IO.Path]::GetFullPath($fields[0].Substring(9))
            ref = if ($branch) { $branch.Substring(7) }
            unavailable = [bool]($fields -cmatch '^(locked|prunable)( |$)')
        }
    }
}

function Get-ReleaseCheckout([string]$Repository, [string]$Worktree, [string]$Common) {
    Assert-ReleasePath $Worktree
    if ($Worktree.Equals($Repository, $pathComparison) -or $Worktree.StartsWith($Common + [IO.Path]::DirectorySeparatorChar, $pathComparison)) {
        throw 'The target must be a linked topic checkout outside the common Git directory.'
    }
    $entries = @(Get-ReleaseWorktrees $Repository | Where-Object { $_.path.Equals($Worktree, $pathComparison) })
    if ($entries.Count -ne 1 -or $entries[0].unavailable -or
        $entries[0].ref -cnotmatch '^refs/heads/(feat|fix|docs|refactor|test|chore)/.+$') {
        throw 'The target must be an available linked worktree on an approved topic branch.'
    }
    $root = [IO.Path]::GetFullPath((Invoke-ReleaseGit $Worktree @('rev-parse','--show-toplevel')))
    $observedCommon = [IO.Path]::GetFullPath((Invoke-ReleaseGit $Worktree @('rev-parse','--path-format=absolute','--git-common-dir')))
    $admin = [IO.Path]::GetFullPath((Invoke-ReleaseGit $Worktree @('rev-parse','--absolute-git-dir')))
    Assert-ReleasePath $admin
    if (!$root.Equals($Worktree, $pathComparison) -or !$observedCommon.Equals($Common, $pathComparison) -or
        ![IO.Path]::GetDirectoryName($admin).Equals((Join-Path $Common 'worktrees'), $pathComparison)) {
        throw 'The linked checkout no longer belongs to the selected repository.'
    }
    return @{ref=$entries[0].ref; admin=$admin; head=(Invoke-ReleaseGit $Worktree @('rev-parse','--verify','HEAD^{commit}'))}
}

function Read-ReleaseRecord([string]$Path) {
    Assert-ReleasePath $Path
    (Read-VoidAgentJsonFile -Path $Path).Text | ConvertFrom-Json -AsHashtable
}

function Get-ReleaseTokenHash {
    if ($env:VAW_WORKTREE_RELEASE_TOKEN -cnotmatch '^[a-f0-9]{64}$') {
        throw 'Set VAW_WORKTREE_RELEASE_TOKEN to the private 32-byte hexadecimal credential for this session.'
    }
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Convert]::FromHexString($env:VAW_WORKTREE_RELEASE_TOKEN))).ToLowerInvariant()
}

function Assert-ReleaseIdentity($State, $Checkout) {
    if (!$Checkout.admin.Equals($State.admin, $pathComparison) -or $Checkout.ref -cne $State.ref -or
        (Read-ReleaseRecord (Join-Path $Checkout.admin 'vaw-release.json')).nonce -cne $State.nonce) {
        throw 'The registered worktree or its branch changed.'
    }
}

function Assert-ReleaseClean([string]$Worktree, [string]$Admin) {
    foreach ($name in 'index.lock','MERGE_HEAD','CHERRY_PICK_HEAD','REVERT_HEAD','rebase-merge','rebase-apply','sequencer','BISECT_START') {
        if (Test-Path -LiteralPath (Join-Path $Admin $name)) { throw "Git is busy at '$Worktree': $name." }
    }
    if (Invoke-ReleaseGit $Worktree @('status','--porcelain=v1','--untracked-files=all','--ignored','--ignore-submodules=none')) {
        throw 'The checkout contains modified, staged, untracked, or ignored files.'
    }
    if (Invoke-ReleaseGit $Worktree @('ls-files','-v') | Where-Object { $_ -cmatch '^[a-zS] ' }) {
        throw 'The checkout contains hidden index entries.'
    }
}

function Get-ReleaseStatus($State) {
    return @{
        id=$State.id; status=$State.status; worktree=$State.worktree; branch=$State.ref.Substring(11)
        owner=$State.owner; coordinator=$State.coordinator; purpose=$State.purpose; exitCondition=$State.exitCondition
        commit=$State.commit; handoff=$State.handoff; acceptedAt=$State.acceptedAt; closedAt=$State.closedAt
        activeUses=@(foreach ($lease in $State.leases.GetEnumerator()) { @{id=$lease.Key;purpose=$lease.Value.purpose;acquiredAt=$lease.Value.acquiredAt} })
    }
}

function Invoke-VoidAgentWorktreeRelease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('register','status','use','release-use','handoff','accept','reopen','close')][string]$Action,
        [Parameter(Mandatory)][ValidatePattern('(?-i:^[a-z0-9][a-z0-9_-]{0,79}$)')][string]$Id,
        [Parameter(Mandatory)][string]$RepositoryPath,
        [string]$WorktreePath,
        [string]$Owner,
        [ValidatePattern('(?-i:^[a-f0-9]{64}$)')][string]$OwnerTokenSha256,
        [string]$Reason,
        [string]$ExitCondition,
        [ValidatePattern('(?-i:^(?:[a-f0-9]{40}|[a-f0-9]{64})$)')][string]$Commit,
        [string]$Handoff,
        [ValidatePattern('(?-i:^[a-z0-9][a-z0-9_-]{0,79}$)')][string]$LeaseId,
        [switch]$ConfirmIdle
    )
    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $false
    if ($Id -ceq 'authority') { throw 'The ID authority is reserved.' }
    Assert-ReleasePath $RepositoryPath
    $repository = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($RepositoryPath))
    $overrides = Invoke-ReleaseGit $repository @('rev-parse','--local-env-vars') |
        Where-Object { $_ -cne 'GIT_CONFIG_COUNT' -and [Environment]::GetEnvironmentVariable($_) }
    if ($overrides) { throw 'Clear Git repository environment overrides before using worktree release.' }
    $root = [IO.Path]::GetFullPath((Invoke-ReleaseGit $repository @('rev-parse','--show-toplevel')))
    $common = [IO.Path]::GetFullPath((Invoke-ReleaseGit $repository @('rev-parse','--path-format=absolute','--git-common-dir')))
    $gitDir = [IO.Path]::GetFullPath((Invoke-ReleaseGit $repository @('rev-parse','--absolute-git-dir')))
    if (!$repository.Equals($root, $pathComparison) -or !$gitDir.Equals($common, $pathComparison)) {
        throw 'Select the primary repository checkout, even when releasing a linked worktree.'
    }
    $store = Join-Path $common 'vaw-worktree-release'
    $stateFile = Join-Path $store "$Id.json"
    Assert-ReleasePath $stateFile
    if ($Action -eq 'status') {
        if (!(Test-Path -LiteralPath $stateFile -PathType Leaf)) { return @{status='not_registered';id=$Id} }
        return Get-ReleaseStatus (Read-ReleaseRecord $stateFile)
    }

    $tokenHash = Get-ReleaseTokenHash
    $authorityPath = Join-Path $store 'authority.json'
    if (!(Test-Path -LiteralPath $authorityPath -PathType Leaf)) { throw 'This repository has no owner-provisioned worktree release authority.' }
    $lockPath = Join-Path $store 'operations.lock'
    Assert-ReleasePath $lockPath
    $lock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
    try {
        $authority = Read-ReleaseRecord $authorityPath
        if ($authority.schemaVersion -ne 1 -or [string]::IsNullOrWhiteSpace($authority.coordinator) -or
            $authority.tokenSha256 -cnotmatch '^[a-f0-9]{64}$') {
            throw 'Invalid worktree release authority.'
        }
        $state = if (Test-Path -LiteralPath $stateFile -PathType Leaf) { Read-ReleaseRecord $stateFile }
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        if ($Action -eq 'register') {
            if ($tokenHash -cne $authority.tokenSha256) { throw 'Registration requires the coordinator credential.' }
            if ($state) { throw "Worktree release '$Id' is already registered." }
            if (!$WorktreePath -or !$OwnerTokenSha256 -or [string]::IsNullOrWhiteSpace($Owner) -or
                [string]::IsNullOrWhiteSpace($Reason) -or [string]::IsNullOrWhiteSpace($ExitCondition) -or
                $Owner -ceq $authority.coordinator -or $OwnerTokenSha256 -ceq $authority.tokenSha256) {
                throw 'Register an assigned worktree with a separate owner credential, purpose, and exit condition.'
            }
            Assert-ReleasePath $WorktreePath
            $worktree = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($WorktreePath))
            $checkout = Get-ReleaseCheckout $repository $worktree $common
            $identityPath = Join-Path $checkout.admin 'vaw-release.json'
            Assert-ReleasePath $identityPath
            if (Test-Path -LiteralPath $identityPath) {
                $identity = Read-ReleaseRecord $identityPath
                if ($identity.id -cne $Id -or $identity.nonce -cnotmatch '^[a-f0-9]{32}$') { throw 'This worktree already has a release assignment.' }
            } else {
                $identity = @{id=$Id;nonce=[Guid]::NewGuid().ToString('N')}
                Write-VoidAgentJsonFile -Path $identityPath -Value $identity | Out-Null
            }
            $state = @{
                schemaVersion=1; id=$Id; status='registered'; worktree=$worktree; admin=$checkout.admin; nonce=$identity.nonce
                ref=$checkout.ref; startingHead=$checkout.head; owner=$Owner; ownerHash=$OwnerTokenSha256
                coordinator=$authority.coordinator; coordinatorHash=$authority.tokenSha256; purpose=$Reason; exitCondition=$ExitCondition
                commit=$null; handoff=$null; acceptedAt=$null; closedAt=$null; leases=[ordered]@{}
            }
        } else {
            if (!$state) { throw "Worktree release '$Id' is not registered." }
            if ($state.schemaVersion -ne 1 -or $state.id -cne $Id -or $state.coordinatorHash -cne $authority.tokenSha256 -or
                $state.coordinator -cne $authority.coordinator) { throw 'The recorded worktree release authority changed.' }

            if ($Action -in 'handoff','close' -and $tokenHash -cne $state.ownerHash) { throw 'This action requires the assigned owner credential.' }
            if ($Action -in 'accept','reopen' -and $tokenHash -cne $state.coordinatorHash) { throw 'This action requires the coordinator credential.' }
            switch ($Action) {
                'use' {
                    if ($state.status -notin 'registered','handed_off' -or !$LeaseId -or [string]::IsNullOrWhiteSpace($Reason)) {
                        throw 'The worktree is closed to new uses or the lease details are missing.'
                    }
                    if ($state.leases.Contains($LeaseId)) {
                        if ($state.leases[$LeaseId].tokenHash -cne $tokenHash) { throw 'That use is registered to another credential.' }
                        return Get-ReleaseStatus $state
                    }
                    $checkout = Get-ReleaseCheckout $repository $state.worktree $common
                    Assert-ReleaseIdentity $state $checkout
                    $state.leases[$LeaseId] = @{tokenHash=$tokenHash;purpose=$Reason;acquiredAt=$now}
                }
                'release-use' {
                    if (!$LeaseId -or !$state.leases.Contains($LeaseId) -or $state.leases[$LeaseId].tokenHash -cne $tokenHash) {
                        throw 'Only the credential that registered a use can release it.'
                    }
                    $state.leases.Remove($LeaseId)
                }
                'handoff' {
                    if ($state.status -notin 'registered','handed_off' -or !$Commit -or [string]::IsNullOrWhiteSpace($Handoff)) {
                        throw 'Handoff requires an open worktree, an exact commit and a coordination reference.'
                    }
                    $checkout = Get-ReleaseCheckout $repository $state.worktree $common
                    Assert-ReleaseIdentity $state $checkout
                    if ($Commit -cne $checkout.head -or $Commit -ceq $state.startingHead) { throw 'The worktree must contain a new committed tip matching the handoff commit.' }
                    Invoke-ReleaseGit $repository @('merge-base','--is-ancestor',$state.startingHead,$Commit) | Out-Null
                    Assert-ReleaseClean $state.worktree $state.admin
                    $state.commit = $Commit
                    $state.handoff = $Handoff
                    $state.status = 'handed_off'
                }
                'accept' {
                    if ($state.status -cne 'handed_off' -or !$Commit -or $Commit -cne $state.commit -or !$ConfirmIdle -or $state.leases.Count) {
                        throw 'Accept the exact handoff commit after all registered uses have ended and after confirming the worktree is idle.'
                    }
                    $checkout = Get-ReleaseCheckout $repository $state.worktree $common
                    Assert-ReleaseIdentity $state $checkout
                    if ($checkout.head -cne $state.commit) { throw 'The topic tip changed after handoff.' }
                    Assert-ReleaseClean $state.worktree $state.admin
                    $state.acceptedAt = $now
                    $state.status = 'accepted'
                }
                'reopen' {
                    if ($state.status -cne 'accepted') { throw 'Only an accepted, unclosed worktree can be reopened.' }
                    $state.commit = $state.handoff = $state.acceptedAt = $null
                    $state.status = 'registered'
                }
                'close' {
                    if ($state.status -ceq 'closed') { return Get-ReleaseStatus $state }
                    if ($state.status -notin 'accepted','closing' -or !$state.acceptedAt -or !$ConfirmIdle -or $state.leases.Count) {
                        throw 'Close requires an accepted handoff, no registered users, and the owner confirming the worktree is idle.'
                    }
                    $cwd = (Get-Location).ProviderPath
                    if ($cwd.Equals($state.worktree, $pathComparison) -or $cwd.StartsWith($state.worktree + [IO.Path]::DirectorySeparatorChar, $pathComparison)) {
                        throw 'Leave the target worktree before closing it.'
                    }
                    if ((Invoke-ReleaseGit $repository @('show-ref','--verify','--hash',$state.ref)) -cne $state.commit) { throw 'The branch no longer points to the accepted commit.' }
                    $present = @(Get-ReleaseWorktrees $repository | Where-Object { $_.path.Equals($state.worktree, $pathComparison) })
                    Assert-ReleasePath $state.worktree
                    if ($state.status -cne 'closing' -or $present.Count -or (Test-Path -LiteralPath $state.worktree) -or (Test-Path -LiteralPath $state.admin)) {
                        $checkout = Get-ReleaseCheckout $repository $state.worktree $common
                        Assert-ReleaseIdentity $state $checkout
                        if ($checkout.head -cne $state.commit) { throw 'The topic tip changed after handoff.' }
                        Assert-ReleaseClean $state.worktree $state.admin
                        $state.status = 'closing'
                        Write-VoidAgentJsonFile -Path $stateFile -Value $state | Out-Null
                        Invoke-ReleaseGit $repository @('worktree','remove','--',$state.worktree) | Out-Null
                    }
                    $remaining = @(Get-ReleaseWorktrees $repository | Where-Object { $_.path.Equals($state.worktree, $pathComparison) })
                    if ($remaining.Count -or (Test-Path -LiteralPath $state.worktree) -or (Test-Path -LiteralPath $state.admin)) {
                        throw 'Git has not removed the complete checkout. The release remains sealed.'
                    }
                    if ((Invoke-ReleaseGit $repository @('show-ref','--verify','--hash',$state.ref)) -cne $state.commit) { throw 'The branch moved during release. The coordinator must reconcile it.' }
                    $state.closedAt = $now
                    $state.status = 'closed'
                }
            }
        }
        Write-VoidAgentJsonFile -Path $stateFile -Value $state | Out-Null
        return Get-ReleaseStatus $state
    } finally { $lock.Dispose() }
}

Export-ModuleMember -Function Invoke-VoidAgentWorktreeRelease
