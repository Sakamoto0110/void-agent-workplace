#Requires -Version 7.3
param([string]$WorkspaceRoot, [string]$DefinitionRoot)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$WorkspaceRoot) {
    Write-Output 'SKIP: pass -WorkspaceRoot for the explicitly authorized live composition probe.'
    return
}
$transactionScript = [IO.Path]::GetFullPath("$PSScriptRoot\..\src\VoidAgent.Composition\Transaction.ps1")
. $transactionScript
$run = [guid]::NewGuid().ToString('D')
$prefix = ".governance/state/composition/probes/$run"
$probe = [IO.Path]::GetFullPath($prefix, $WorkspaceRoot)
$operations = [Collections.Generic.List[string]]::new()
$assertions = 0

function Assert-Probe([bool]$Value, [string]$Message) {
    if (!$Value) { throw $Message }
    $script:assertions++
}

function Assert-Refused([scriptblock]$Action, [string]$Pattern) {
    $message = ''
    try { $null = & $Action }
    catch { $message = $_.Exception.Message }
    Assert-Probe ($message -match $Pattern) "Expected refusal matching '$Pattern'. Got '$message'."
}

function New-ProbeId {
    $id = [guid]::NewGuid().ToString('D')
    $operations.Add($id)
    return $id
}

function Remove-ProbeJournal($Session) {
    # Delete only terminal journals created by this run. Reject unexpected
    # children instead of recursively cleaning a shared directory.
    if (!(Open-CompositionStore $Session)) { return }
    $journal = $Session.Journal
    if ((Get-CompositionDirectory $Session $journal) -eq 'absent') {
        $journal = $Session.Staging
        if ((Get-CompositionDirectory $Session $journal) -eq 'absent') { return }
    }
    else {
        $record = Read-CompositionJournal $Session
        if ((Get-CompositionTransactionState $journal) -ne 'rolled_back' -or
            @($record.Files | Where-Object { !$_.Path.StartsWith("$prefix/", [StringComparison]::Ordinal) }).Count) {
            throw "Retaining unresolved or unrelated journal '$journal'."
        }
    }
    foreach ($entry in [IO.Directory]::GetFileSystemEntries($journal)) {
        $name = [IO.Path]::GetFileName($entry)
        if ($name -ceq 'dir-2') {
            $lease = [VoidAgent.CompositionLease]::Open($entry, $true, 0)
            $lease.Dispose()
            [VoidAgent.CompositionLease]::DeleteEmptyDirectory($entry, $lease.Id)
        }
        elseif ($name -cmatch '^((new|withdrawn)-[01]|committed|reverting|rolled_back|[A-F0-9]{64}\.json)$') {
            $null = Get-CompositionStamp $entry
            [IO.File]::Delete($entry)
        }
        else { throw "Unknown journal child '$entry'." }
    }
    $Session.Pins[$journal].Dispose()
    [VoidAgent.CompositionLease]::DeleteEmptyDirectory($journal, $Session.Pins[$journal].Id)
}

# A new GUID is the only writable output subtree. Never create a second
# workspace, initialize Git, or touch an existing composition output.
$setup = Open-CompositionSession $WorkspaceRoot $run
try {
    Assert-CompositionStoreReady $setup
    $null = Open-CompositionStore $setup -Create
    $parent = [IO.Path]::GetDirectoryName($probe)
    if ((Get-CompositionDirectory $setup $parent) -eq 'absent') {
        [VoidAgent.CompositionLease]::CreateDirectory($parent)
        $null = Get-CompositionDirectory $setup $parent -Required
    }
    [VoidAgent.CompositionLease]::CreateDirectory($probe)
    $probeId = Get-CompositionDirectory $setup $probe -Required
    $original = "$probe\original.bin"
    Write-CompositionBytes $original ([byte[]](0, 1, 2, 255))
    $prior = Get-CompositionStamp $original
}
finally { Close-CompositionSession $setup }

$targets = @(
    @{ Path = "$prefix/original.bin"; Before = $prior.Split(':')[-1]; Bytes = [byte[]](3, 4) }
    @{ Path = "$prefix/nested/new.bin"; Before = 'absent'; Bytes = [byte[]](5, 6, 7) }
)
$request = @{ Root = $WorkspaceRoot; Files = $targets; MaxBytes = 9; Validate = {} }
$second = "$probe\nested\new.bin"

function Assert-Original {
    Assert-Probe ((Get-CompositionStamp $original) -ceq $prior) 'Original bytes or file ID changed.'
    Assert-Probe (![IO.Directory]::Exists("$probe\nested")) 'Unexpected created directory after recovery.'
}

function Invoke-ProbeInterruption([string]$Id, [string]$Command, [int]$Boundary, [switch]$Undo, [switch]$Unpublished) {
    # Stop an independent writer at an actual filesystem boundary. No catch,
    # finally, in-memory plan or test callback survives the process exit.
    $PSNativeCommandUseErrorActionPreference = $false
    & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -Command {
        param($Script, $Workspace, $Files, $Id, $Command, $Boundary, $Undo)
        $ErrorActionPreference = 'Stop'
        . $Script
        $global:remaining = $Boundary
        $stop = {
            $global:remaining--
            if (!$global:remaining) { [Environment]::Exit(73) }
        }
        if ($Command -in 'RenameJournal', 'RemoveDirectory') {
            $text = if ($Command -eq 'RenameJournal') { '[IO.Directory]::Move($stage, $Session.Journal)' }
                    else { '[VoidAgent.CompositionLease]::DeleteEmptyDirectory(' }
            $line = Select-String -LiteralPath $Script -SimpleMatch $text
            $null = Set-PSBreakpoint -Script $Script -Line $line.LineNumber -Action $stop
        }
        else { $null = Set-PSBreakpoint -Command $Command -Action $stop }
        if ($Undo) { $null = Undo-CompositionWrite $Workspace $Id }
        else {
            $null = Invoke-CompositionWrite -Root $Workspace -Files $Files -OperationId $Id -MaxBytes 9 -Validate {}
        }
        if ($Command -eq 'AfterCommit') { [Environment]::Exit(73) }
    } -Args @($transactionScript, $WorkspaceRoot, $targets, $Id, $Command, $Boundary, [bool]$Undo)
    Assert-Probe ($LASTEXITCODE -eq 73) "Did not interrupt at $Command #$Boundary (undo=$Undo)."
    if ($Unpublished) { Assert-Original }
    elseif ($Command -eq 'AfterCommit') {
        Assert-Probe ([IO.File]::Exists($second) -and (Get-CompositionStamp $original) -cne $prior) 'Commit did not survive exit.'
    }
    else { Assert-Refused { Invoke-CompositionWrite @request } "Unresolved composition transaction '$Id'" }
    $result = Undo-CompositionWrite $WorkspaceRoot $Id
    Assert-Probe ($result.State -eq 'rolled_back') 'Process interruption was not recovered.'
    if ($Unpublished) { Assert-Probe ($result.Unpublished -and !$result.Changed.Count) 'Staging touched live outputs.' }
    Assert-Original
}

try {
    Assert-Refused { Invoke-CompositionWrite @request -OperationId '../escape' } 'Invalid composition operation'
    foreach ($suffix in '../outside', 'a/../../b', 'alias.', 'file:stream', 'AUX.dat', '.git/config', 'a\b', 'name~1', 'a//b') {
        Assert-Refused { Assert-CompositionOutputPath "$prefix/$suffix" } 'Unsafe composition'
    }
    foreach ($bad in 'project/source.cpp', 'C:/out', '.governance/state/composition/transactions/id') {
        Assert-Refused { Assert-CompositionOutputPath $bad } 'Outside composition'
    }
    $request.MaxBytes = 8
    Assert-Refused { Invoke-CompositionWrite @request } 'budget exceeded'
    $request.MaxBytes = 9
    $targets[0].Before = 'absent'
    Assert-Refused { Invoke-CompositionWrite @request } 'preimage changed'
    $targets[0].Before = $prior.Split(':')[-1]
    $request.Validate = {
        param($Phase)
        if ($Phase -eq 'before') { [IO.File]::WriteAllBytes($original, [byte[]](88)) }
    }
    Assert-Refused { Invoke-CompositionWrite @request } 'identity or content changed'
    Assert-Probe ([IO.File]::ReadAllBytes($original)[0] -eq 88) 'A concurrent preimage change was overwritten.'
    [IO.File]::WriteAllBytes($original, [byte[]](0, 1, 2, 255))
    $request.Validate = {}
    $plan = Invoke-CompositionWrite @request -WhatIf
    Assert-Probe ($plan.State -eq 'planned' -and $plan.Changed.Count -eq 2) 'Preview changed outputs.'
    Assert-Original

    $id = New-ProbeId
    $result = Invoke-CompositionWrite @request -OperationId $id
    Assert-Probe ($result.State -eq 'committed' -and $result.Changed.Count -eq 2) 'Commit failed.'
    $updated = Get-CompositionStamp $original
    Assert-Probe ($updated -ne $prior -and [IO.File]::Exists($second)) 'Missing updated outputs.'
    Assert-Refused { Invoke-CompositionWrite @request -OperationId $id } 'already used'
    $same = @(foreach ($target in $targets) {
        $stamp = Get-CompositionStamp ([IO.Path]::GetFullPath($target.Path, $WorkspaceRoot))
        @{ Path = $target.Path; Before = $stamp.Split(':')[-1]; Bytes = $target.Bytes }
    })
    $again = Invoke-CompositionWrite -Root $WorkspaceRoot -Files $same -MaxBytes 0 -Validate {}
    Assert-Probe ($again.State -eq 'unchanged' -and !$again.OperationId -and !$again.Changed.Count) 'Repeat wrote outputs.'
    $undo = Undo-CompositionWrite $WorkspaceRoot $id
    Assert-Probe ($undo.State -eq 'rolled_back' -and $undo.Changed.Count -eq 2) 'Explicit undo failed.'
    Assert-Probe (!(Undo-CompositionWrite $WorkspaceRoot $id).Changed.Count) 'Repeated undo touched outputs.'
    Assert-Original

    $request.Validate = { param($Phase) if ($Phase -eq 'after') { throw 'changed input' } }
    $id = New-ProbeId
    Assert-Refused { Invoke-CompositionWrite @request -OperationId $id } 'rolled back.*changed input'
    $request.Validate = {}
    Assert-Original

    $request.Validate = {
        Invoke-CompositionWrite -Root $WorkspaceRoot -Files @() -MaxBytes 0 -Validate {}
    }
    Assert-Refused { Invoke-CompositionWrite @request } 'Another composition transaction'
    $request.Validate = {}
    $reader = [IO.File]::Open($original, 'Open', 'Read', 'Read')
    try {
        $id = New-ProbeId
        Assert-Refused { Invoke-CompositionWrite @request -OperationId $id } 'rolled back'
        Assert-Probe ($reader.ReadByte() -eq 0) 'Active reader was disturbed.'
    }
    finally { $reader.Dispose() }
    Assert-Original

    $alias = "$probe\alias.bin"
    $null = New-Item -ItemType HardLink -Path $alias -Target $original
    try { Assert-Refused { Invoke-CompositionWrite @request } 'Hard-linked' }
    finally { [IO.File]::Delete($alias) }
    $redirect = "$probe\redirect"
    [VoidAgent.CompositionLease]::CreateDirectory($redirect)
    $null = New-Item -ItemType Junction -Path "$probe\nested" -Target $redirect
    try {
        Assert-Refused { Invoke-CompositionWrite @request } 'redirect'
        Assert-Probe (![IO.Directory]::GetFileSystemEntries($redirect).Count) 'A redirect received output.'
    }
    finally {
        [IO.Directory]::Delete("$probe\nested", $false)
        [IO.Directory]::Delete($redirect, $false)
    }
    Assert-Original

    # An edit made after the write stops commit. Restore the unaffected
    # original, retain the edit, and require explicit conflict resolution.
    $request.Validate = {
        param($Phase)
        if ($Phase -eq 'after') { [IO.File]::WriteAllBytes($second, [byte[]](77)) }
    }
    $id = New-ProbeId
    Assert-Refused { Invoke-CompositionWrite @request -OperationId $id } "Unresolved composition transaction '$id'"
    $request.Validate = {}
    Assert-Probe ((Get-CompositionStamp $original) -ceq $prior) 'Unaffected prior file was not recovered.'
    Assert-Probe ([IO.File]::ReadAllBytes($second)[0] -eq 77) 'An external edit was overwritten.'
    Assert-Refused { Invoke-CompositionWrite @request } "Unresolved composition transaction '$id'"
    [IO.File]::WriteAllBytes($second, $targets[1].Bytes)
    $null = Undo-CompositionWrite $WorkspaceRoot $id
    Assert-Original

    $id = New-ProbeId
    $null = Invoke-CompositionWrite @request -OperationId $id
    [IO.File]::Move($second, "$probe\held.bin")
    [IO.File]::Copy("$probe\held.bin", $second)
    $replacement = Get-CompositionStamp $second
    Assert-Refused { Undo-CompositionWrite $WorkspaceRoot $id } 'identity or content changed'
    Assert-Probe ((Get-CompositionStamp $second) -ceq $replacement) 'An identical replacement was overwritten.'
    [IO.File]::Delete($second)
    [IO.File]::Move("$probe\held.bin", $second)
    [IO.Directory]::Move("$probe\nested", "$probe\held")
    [VoidAgent.CompositionLease]::CreateDirectory("$probe\nested")
    Assert-Refused { Undo-CompositionWrite $WorkspaceRoot $id } 'Changed composition directory'
    [IO.Directory]::Delete("$probe\nested", $false)
    [IO.Directory]::Move("$probe\held", "$probe\nested")
    Write-CompositionBytes "$probe\nested\external.bin" ([byte[]](17))
    Assert-Refused { Undo-CompositionWrite $WorkspaceRoot $id } 'Unresolved composition'
    Assert-Probe ([IO.File]::ReadAllBytes("$probe\nested\external.bin")[0] -eq 17) 'An unrelated child was deleted.'
    [IO.File]::Delete("$probe\nested\external.bin")
    $null = Undo-CompositionWrite $WorkspaceRoot $id
    Assert-Original

    # Journal publication, owned directory creation, first replacement and
    # final output creation, followed by the symmetric recovery boundaries.
    foreach ($boundary in 1, 2, 3) {
        Invoke-ProbeInterruption (New-ProbeId) 'Write-CompositionBytes' $boundary -Unpublished
    }
    Invoke-ProbeInterruption (New-ProbeId) 'RenameJournal' 1 -Unpublished
    Invoke-ProbeInterruption (New-ProbeId) 'Set-CompositionDirectory' 1
    Invoke-ProbeInterruption (New-ProbeId) 'Set-CompositionFile' 1
    Invoke-ProbeInterruption (New-ProbeId) 'Set-CompositionFile' 2
    Invoke-ProbeInterruption (New-ProbeId) 'Write-CompositionBytes' 4
    Invoke-ProbeInterruption (New-ProbeId) 'AfterCommit' 1
    foreach ($boundary in 1, 2) {
        $id = New-ProbeId
        $null = Invoke-CompositionWrite @request -OperationId $id
        Invoke-ProbeInterruption $id 'Set-CompositionFile' $boundary -Undo
    }
    $id = New-ProbeId
    $null = Invoke-CompositionWrite @request -OperationId $id
    Invoke-ProbeInterruption $id 'RemoveDirectory' 1 -Undo
    $id = New-ProbeId
    $null = Invoke-CompositionWrite @request -OperationId $id
    Invoke-ProbeInterruption $id 'Write-CompositionBytes' 2 -Undo

    if ($DefinitionRoot) {
        # Withdraw an installed consumer reference while another reader holds
        # the exact same package. The only writable files are the two new
        # references in this run's private probe. No product is uninstalled.
        . (Join-Path (Split-Path $transactionScript) 'Definition.ps1')
        $commit = git --no-optional-locks -C $DefinitionRoot rev-parse HEAD
        $review = Read-CompositionDefinition $DefinitionRoot $commit
        $shared = $review.Definition.packages | Group-Object manifest | Where-Object {
            @($_.Group.consumer | Sort-Object -Unique).Count -gt 1
        } | Select-Object -First 1
        if (!$shared) { throw 'Supply a composition with a shared package.' }
        $manifest = [IO.Path]::GetFullPath($shared.Name,$WorkspaceRoot)
        $held = [IO.File]::Open($manifest,'Open','Read','Read')
        $ids = @()
        try {
            $identity = Get-CompositionStamp $manifest
            foreach ($claim in $shared.Group | Sort-Object consumer -Unique | Select-Object -First 2) {
                Assert-Probe ($identity.Split(':')[-1] -eq $claim.sha256) 'Shared package pin differs.'
                $id = New-ProbeId
                $entry = @{ Path="$prefix/reader-$($ids.Count).json"; Before='absent'
                    Bytes=[Text.Encoding]::UTF8.GetBytes(($claim | ConvertTo-Json -Compress)) }
                $null = Invoke-CompositionWrite -Root $WorkspaceRoot -OperationId $id -Files @($entry) -MaxBytes 4096 -Validate {}
                $ids += $id
            }
            $other = Join-Path $probe 'reader-1.json'
            $otherId = Get-CompositionStamp $other
            $otherReader = [IO.File]::Open($other,'Open','Read','Read')
            try {
                $null = Undo-CompositionWrite -Root $WorkspaceRoot -OperationId $ids[0]
                Assert-Probe (![IO.File]::Exists((Join-Path $probe 'reader-0.json'))) 'Consumer reference remains.'
                Assert-Probe ((Get-CompositionStamp $other) -ceq $otherId -and $otherReader.ReadByte() -ge 0) 'Other consumer changed.'
                Assert-Probe ((Get-CompositionStamp $manifest) -ceq $identity -and $held.ReadByte() -ge 0) 'Shared input changed.'
            } finally { $otherReader.Dispose() }
        } finally {
            $held.Dispose()
            foreach ($id in $ids) { $null = Undo-CompositionWrite -Root $WorkspaceRoot -OperationId $id }
        }
        Assert-Probe ((Get-CompositionStamp $manifest) -ceq $identity) 'Last consumer took ownership of the shared input.'
    }
    Write-Output "PASS: $assertions composition recovery assertions on the selected live filesystem."
}
finally {
    foreach ($id in $operations) {
        $cleanup = Open-CompositionSession $WorkspaceRoot $id
        try { Remove-ProbeJournal $cleanup }
        finally { Close-CompositionSession $cleanup }
    }
    $cleanup = Open-CompositionSession $WorkspaceRoot $run
    try {
        $null = Open-CompositionStore $cleanup
        $null = Get-CompositionDirectory $cleanup $parent -Required
        if ((Get-CompositionDirectory $cleanup $probe -Required) -cne $probeId) { throw 'Probe directory changed.' }
        Assert-CompositionStamp $original $prior
        [IO.File]::Delete($original)
        $cleanup.Pins[$probe].Dispose()
        [VoidAgent.CompositionLease]::DeleteEmptyDirectory($probe, $probeId)
    }
    finally { Close-CompositionSession $cleanup }
}
