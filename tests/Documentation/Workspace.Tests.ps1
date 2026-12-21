#Requires -Version 7.3
# Exercise one shared scope and four project scopes without a registration.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$DataLab)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$runner = (Resolve-Path -LiteralPath $DataLab).Path

function Get-Digest([string]$Text) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text)))
}

$box = [IO.Directory]::CreateTempSubdirectory('vaw-workspace-')
try {
    $literal = 'Quartz retains each draft until explicit approval.'
    $decision = "# Draft retention`n`n$literal"
    # Reuse a document ID and path across scopes to exercise qualified lookup.
    $members = foreach ($id in 'shared', 'reader', 'writer', 'viewer', 'service') {
        $folder = Join-Path $box.FullName $id
        $docs = [IO.Directory]::CreateDirectory((Join-Path $folder 'docs')).FullName
        $text = if ($id -eq 'writer') { $decision } else { "# $id`n`nThe $id guide describes approvals." }
        [IO.File]::WriteAllText((Join-Path $docs 'guide.md'), $text)
        $sources = @(@{ id='guide'; kind='doc'; path='docs/guide.md' })
        if ($id -eq 'writer') {
            [IO.File]::WriteAllText((Join-Path $docs 'prior.md'), "# Draft retention`n`nQuartz discarded drafts.")
            $sources += @{ id='prior'; kind='doc'; path='docs/prior.md'; lifecycle='historical' }
        }
        $manifest = @{ scope=$id; repository="sample-$id"; default='exclude'; sources=$sources }
        $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $docs 'search-scope.json') -Encoding utf8
        @{ id=$id; folder=$id; revision=(Get-Digest $text).ToLowerInvariant() }
    }
    $request = @{
        installation='sample-workspace'; scopes=$members; identity='writer::guide'
        query='Quartz draft retention'; anchor='draft-retention'; literal=$literal
        sectionSha256=Get-Digest $decision
    }
    $output = $request | ConvertTo-Json -Depth 5 -Compress | & $runner workspace $box.FullName
    if ($LASTEXITCODE) { throw "Workspace rehearsal failed with exit code $LASTEXITCODE." }
    $trace = $output | ConvertFrom-Json
    if ($trace.owner -cne $request.installation -or $trace.bindings -ne 5 -or
        !$trace.globalRejected -or !$trace.foreignBindingsRejected -or
        $trace.identity -cne $request.identity -or $trace.history -cne 'writer::prior' -or
        $trace.initial.sectionSha256 -cne $request.sectionSha256 -or
        $trace.initial.payload -ceq $trace.edited.payload -or
        $trace.restored.payload -cne $trace.edited.payload -or
        $trace.rollback.payload -cne $trace.initial.payload) {
        throw 'Workspace binding, visibility or evidence mismatch.'
    }
    if (($trace.stages.name -join '/') -cne 'initial/edited/revoked/restored/rollback') {
        throw 'Missing workspace transition.'
    }
    foreach ($stage in $trace.stages) {
        if ($stage.name -eq 'revoked') {
            if ($stage.documents -ne 4 -or $null -ne $stage.rank) { throw 'Revocation left a document visible.' }
        } elseif ($stage.documents -ne 6 -or $stage.rank -ne 1) {
            throw "Unexpected workspace index or ranking at $($stage.name)."
        }
    }
    'PASS five synthetic scopes, ranked evidence, access revocation, restoration and rollback'
} finally {
    $box.Refresh()
    if ($box.Parent.FullName -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath())) -and
        $box.Name.StartsWith('vaw-workspace-') -and !$box.LinkTarget) {
        $box.Delete($true)
    }
}
