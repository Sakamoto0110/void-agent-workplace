#Requires -Version 7.5
# This reader has no dependency on the machine registry. A reviewed Git commit
# is required even if a caller only intends to reuse existing checkouts.
function Get-CompositionDigest([byte[]]$Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-CompositionObjectDigest($Value) {
    Get-CompositionDigest ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 48 -Compress)))
}

function Assert-CompositionJsonKeys([System.Text.Json.JsonElement]$Node) {
    switch ($Node.ValueKind) {
        Object {
            $seen = @{}
            foreach ($property in $Node.EnumerateObject()) {
                if ($seen.ContainsKey($property.Name)) { throw "Duplicate property '$($property.Name)'." }
                $seen[$property.Name] = $true
                Assert-CompositionJsonKeys $property.Value
            }
        }
        Array { foreach ($value in $Node.EnumerateArray()) { Assert-CompositionJsonKeys $value } }
    }
}

function Read-CompositionJson([string]$Text) {
    $document = [System.Text.Json.JsonDocument]::Parse($Text)
    try { Assert-CompositionJsonKeys $document.RootElement }
    finally { $document.Dispose() }
    ConvertFrom-Json -InputObject $Text -AsHashtable -NoEnumerate -DateKind String
}

function Assert-CompositionShape($Object, [string[]]$Keys, [string[]]$Optional = @()) {
    if ($Object -isnot [Collections.IDictionary]) { throw 'Expected a composition object.' }
    foreach ($key in $Object.Keys) {
        if ($key -cnotin ($Keys + $Optional)) { throw "Unreviewed composition field '$key'." }
    }
    foreach ($key in $Keys) {
        if ($key -cnotin $Object.Keys -or $null -eq $Object[$key]) { throw "Missing composition field '$key'." }
    }
}

function Assert-CompositionName($Value, [string]$Pattern = '^[a-zA-Z0-9][a-zA-Z0-9._-]{0,119}\z') {
    if ($Value -isnot [string] -or $Value -cnotmatch $Pattern) { throw 'Invalid portable value.' }
}

function Assert-CompositionRelative($Path) {
    Assert-CompositionName $Path '^[A-Za-z0-9][A-Za-z0-9._/-]{0,400}\z'
    foreach ($part in $Path.Split('/')) {
        Assert-CompositionName $part '^[A-Za-z0-9_][A-Za-z0-9._-]{0,199}\z'
        if ($part -match '\.$|^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)') { throw 'Reserved path component.' }
    }
}

function Get-CompositionOrder($Workplace, $Definition) {
    Assert-CompositionShape $Workplace @('schemaVersion','displayName','governance','id','members','platformVersion','profileRevision','revision')
    Assert-CompositionShape $Definition @('schemaVersion','workplaceSha256','recipeSha256','sources','dependencies','packages')
    foreach ($item in $Workplace,$Definition) {
        if ($item.schemaVersion -isnot [long] -or $item.schemaVersion -ne 1) { throw 'Unsupported composition or workplace revision.' }
    }
    Assert-CompositionName $Workplace.id
    Assert-CompositionName $Workplace.displayName '^[\p{L}\d][\p{L}\d ._-]{0,95}\z'
    Assert-CompositionName $Workplace.platformVersion '^\d+(\.\d+){3}\z'
    foreach ($revision in $Workplace.revision,$Workplace.profileRevision) { Assert-CompositionName $revision '^\d+\z' }
    Assert-CompositionShape $Workplace.governance @('authority') @('blockedOperations')
    Assert-CompositionShape $Workplace.governance.authority @() @('baseline','documentation','evidence','instructions','solution')
    foreach ($path in $Workplace.governance.authority.Values) {
        Assert-CompositionRelative ($path -creplace '^\.governance/','')
        if ($path -notmatch '\.(md|slnx|slnf|sln)\z') { throw 'Unsupported governance locator.' }
    }
    if ($Workplace.governance.Contains('blockedOperations')) {
        if ($Workplace.governance.blockedOperations -isnot [array]) { throw 'Invalid blocked operations.' }
        foreach ($op in $Workplace.governance.blockedOperations) { Assert-CompositionName $op '^(push|publish|deploy|release)\z' }
    }
    if ($Workplace.members -isnot [array] -or !$Workplace.members.Count -or
        $Definition.sources -isnot [array] -or $Definition.dependencies -isnot [array] -or
        $Definition.packages -isnot [array]) { throw 'Composition collections must be arrays with declared membership.' }

    $pending = [ordered]@{}
    $folders = @{}
    $origins = @{}
    foreach ($m in $Workplace.members) {
        Assert-CompositionShape $m @('profileId','remoteName')
        Assert-CompositionName $m.profileId
        if ($m.remoteName -cne 'origin' -or $pending.Contains($m.profileId)) { throw 'Duplicate owner or unsupported remote name.' }
        $pending[$m.profileId] = @()
    }
    foreach ($s in $Definition.sources) {
        Assert-CompositionShape $s @('id','folder','repository','commit')
        Assert-CompositionName $s.id
        Assert-CompositionName $s.folder
        Assert-CompositionRelative $s.folder
        Assert-CompositionName $s.repository '^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?/[\w-]+/[A-Za-z0-9_][A-Za-z0-9_.-]*\.git\z'
        Assert-CompositionName $s.commit '^[0-9a-f]{40}\z'
        if ($s.id -cnotin $pending.Keys -or $s.folder -in 'Integration','SDKs','Worktrees','Evidence','artifacts' -or
            $folders.ContainsKey($s.folder) -or $origins.ContainsKey($s.repository) -or $s.id -in $folders.Values) {
            throw "Ambiguous repository owner or path for '$($s.id)'."
        }
        $folders[$s.folder] = $s.id
        $origins[$s.repository] = $s.id
    }
    if ($pending.Count -ne $folders.Count) { throw 'Missing source for a workplace member.' }
    foreach ($edge in $Definition.dependencies) {
        Assert-CompositionShape $edge @('consumer','requires','kind')
        Assert-CompositionName $edge.kind '^(build|documentation)\z'
        foreach ($name in $edge.consumer,$edge.requires) {
            Assert-CompositionName $name
            if ($name -cnotin $pending.Keys) { throw 'Unknown dependency endpoint.' }
        }
        if ($edge.kind -ceq 'build') { $pending[$edge.consumer] += $edge.requires }
    }
    $claims = @{}
    foreach ($p in $Definition.packages) {
        Assert-CompositionShape $p @('id','consumer','manifest','sha256') @('selector','consumerInputs')
        Assert-CompositionName $p.id
        Assert-CompositionName $p.consumer
        Assert-CompositionRelative $p.manifest
        Assert-CompositionName $p.sha256 '^[a-f0-9]{64}\z'
        if ($p.Contains('selector')) { Assert-CompositionRelative $p.selector }
        if ($p.Contains('consumerInputs')) {
            if ($p.consumerInputs -isnot [Collections.IDictionary] -or !$p.consumerInputs.Count) {
                throw 'Invalid consumer input mapping.'
            }
            foreach ($name in $p.consumerInputs.Keys) {
                Assert-CompositionRelative $name
                Assert-CompositionRelative $p.consumerInputs[$name]
            }
        }
        $key = "$($p.consumer)/$($p.id)"
        if ($p.consumer -cnotin $pending.Keys -or $claims.ContainsKey($key) -or
            $p.manifest -cnotmatch '^SDKs/.+/(sdk|manifest)\.json\z') { throw "Invalid package claim '$key'." }
        $claims[$key] = $true
    }
    $order = @()
    while ($pending.Count) {
        $ready = @($pending.Keys | Where-Object { !@($pending[$_] | Where-Object { $_ -notin $order }).Count })
        if (!$ready.Count) { throw "Build dependency cycle among $($pending.Keys -join ', ')." }
        foreach ($id in $ready) { $order += $id; $pending.Remove($id) }
    }
    $order
}

function Assert-CompositionRecipe($Recipe, $Definition) {
    Assert-CompositionShape $Recipe @('schemaVersion','name','configurations','requiredFiles','managed','native') @('groups','baseline','catalogDigests','referenceProperties')
    if ($Recipe.schemaVersion -ne 1 -or $Recipe.managed -isnot [array] -or $Recipe.native -isnot [array]) { throw 'Invalid solution recipe.' }
    Assert-CompositionName $Recipe.name
    $allowed = $Definition.sources.id
    $uses = @{}
    foreach ($source in $Recipe.managed + $Recipe.native) {
        if ($source.member -cnotin $allowed) { throw 'Unknown solution member.' }
        $uses[$source.member] = $true
        if ($source.Contains('source')) { Assert-CompositionRelative $source.source }
        Assert-CompositionRelative $source.folder
    }
    if ($uses.Count -ne $allowed.Count) { throw 'Missing solution member.' }
    foreach ($item in $Recipe.managed) {
        Assert-CompositionShape $item @('member','folder','source') @('startup','verifyFileHash')
        if ($item.Contains('verifyFileHash')) {
            $check = $item.verifyFileHash
            Assert-CompositionShape $check @('properties','targets','catalog','sha256')
            Assert-CompositionName $check.properties '^\.local/[\w.-]+\.props\z'
            Assert-CompositionRelative $check.targets
            $matchesPin = @($Definition.packages | Where-Object {
                $_.consumer -ceq $item.member -and $_.manifest -ceq $check.catalog -and $_.sha256 -ceq $check.sha256
            })
            if ($matchesPin.Count -ne 1) { throw 'Managed SDK selection differs from package requirements.' }
        }
    }
    foreach ($item in $Recipe.native) {
        Assert-CompositionShape $item @('member','folder','primary','declarations','options') @('configureProject','subprojects','tests','source','requires','companions')
        if ($item.Contains('subprojects')) {
            Assert-CompositionShape $item.subprojects @('directory','function','definition')
            Assert-CompositionRelative $item.subprojects.definition
            Assert-CompositionRelative $item.subprojects.directory
        }
        if ($item.Contains('tests')) {
            Assert-CompositionShape $item.tests @('file') @('rangeVariable','caseList','caseTarget')
            Assert-CompositionRelative $item.tests.file
        }
        foreach ($path in $item.declarations.Keys) { Assert-CompositionRelative $path }
        foreach ($name in $item.options.Keys) {
            if ($name -match '(SECRET|TOKEN|PASSWORD|CREDENTIAL|PRIVATE_KEY)' -or
                $item.options[$name] -notmatch '^(@\w+/)?[\w.-][\w./-]*\z') { throw 'Nonportable build parameter.' }
        }
        if ($item.Contains('requires') -and !($Definition.dependencies | Where-Object {
            $_.kind -ceq 'build' -and $_.consumer -ceq $item.member -and $_.requires -ceq $item.requires
        })) { throw 'Undeclared native build dependency.' }
    }
    if ($Recipe.Contains('baseline')) {
        $selector = $Recipe.baseline
        Assert-CompositionShape $selector @('member','source','root','requiredFiles')
        Assert-CompositionRelative $selector.root
        if (!($Definition.packages | Where-Object {
            $_.consumer -ceq $selector.member -and $_['selector'] -ceq $selector.source -and
            $_.manifest.StartsWith($selector.root + '/', [StringComparison]::Ordinal)
        })) { throw 'Unmatched package selector.' }
    }
    if ($Recipe.Contains('catalogDigests')) {
        foreach ($entry in $Recipe.catalogDigests) {
            Assert-CompositionShape $entry @('manifest','key','file')
            Assert-CompositionRelative $entry.file
            if ($entry.manifest -cnotin $Definition.packages.manifest) { throw 'Unpinned catalog.' }
        }
    }
    foreach ($entry in $Recipe.requiredFiles) {
        Assert-CompositionRelative $entry
        if ($entry -cnotmatch '^SDKs/') { throw 'Unsupported package input.' }
    }
}

function Assert-CompositionPublicText([string]$Text) {
    # Check common machine and credential markers in prose as well as data.
    # The content review of the five files remains a separate decision.
    if ($Text -match '(?im)(?:\b[a-z]:[\\/]|\\\\[^\\\s]+\\|/(?:home|Users|private/var|mnt)/|https?://[^/\s]+@|-----BEGIN [^-\r\n]*PRIVATE KEY-----|\b(?:authorization:\s*bearer|password|api[_-]?key|access[_-]?token)\s*[:= ]\s*\S|\.governance/(?:state|databases|recovery|\.local)/|(?:^|[/\\])(?:bindings|activations)\.json\b)') {
        throw 'Private state or a machine-specific value was found in portable content.'
    }
}

function Read-CompositionDefinition {
    param([string]$DefinitionRoot, [string]$Revision)
    Set-StrictMode -Version Latest
    Assert-CompositionName $Revision '^[a-f0-9]{40}\z'
    $head = & git --no-optional-locks --no-lazy-fetch -C $DefinitionRoot rev-parse --verify HEAD
    if ($LASTEXITCODE -or $head -cne $Revision) { throw 'The reviewed composition revision is not checked out.' }
    $expected = @('.gitattributes','README.md','composition.json','recipes/solution.json','workplace.json')
    $tree = @(& git --no-optional-locks --no-lazy-fetch -C $DefinitionRoot ls-tree -r --full-tree $Revision)
    if ($LASTEXITCODE -or $tree.Count -ne $expected.Count) { throw 'Unexpected composition Git tree.' }
    $contents = @{}
    $utf8 = [Text.UTF8Encoding]::new($false,$true)
    foreach ($item in $tree) {
        if ($item -cnotmatch '^100644 blob ([a-f0-9]{40})\t(.+)\z' -or $Matches[2] -cnotin $expected) {
            throw 'Unapproved file or link in composition tree.'
        }
        $name = $Matches[2]
        $object = $Matches[1]
        $lease = [VoidAgent.CompositionLease]::Open([IO.Path]::GetFullPath($name,$DefinitionRoot),$false,256KB)
        if (!$lease) { throw "Missing portable input '$name'." }
        try { $contents[$name] = $lease.ReadBytes() } finally { $lease.Dispose() }
        $fileId = & git --no-optional-locks --no-lazy-fetch -C $DefinitionRoot hash-object --no-filters -- $name
        if ($LASTEXITCODE -or $fileId -cne $object) { throw "Changed Git input '$name'." }
        Assert-CompositionPublicText ($utf8.GetString($contents[$name]))
    }
    # Compare raw blobs in the archive to the files we will actually parse.
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = [Diagnostics.ProcessStartInfo]::new('git')
    $proc.StartInfo.WorkingDirectory = $DefinitionRoot
    $proc.StartInfo.UseShellExecute = $false
    $proc.StartInfo.RedirectStandardOutput = $true
    foreach ($arg in '--no-lazy-fetch','archive','--format=zip',$Revision) { $proc.StartInfo.ArgumentList.Add($arg) }
    $stream = [IO.MemoryStream]::new()
    $archive = $null
    try {
        if (!$proc.Start()) { throw 'Cannot inspect composition archive.' }
        $chunk = [byte[]]::new(16384)
        while (($n = $proc.StandardOutput.BaseStream.Read($chunk,0,$chunk.Length)) -gt 0) {
            if ($stream.Length + $n -gt 2MB) { $proc.Kill(); throw 'Composition archive too large.' }
            $stream.Write($chunk,0,$n)
        }
        $proc.WaitForExit()
        if ($proc.ExitCode) { throw 'Could not check the composition archive.' }
        $stream.Position = 0
        $archive = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read)
        $seen = @{}
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName
            if ($name -ceq 'recipes/' -and !$entry.Length) { continue }
            if ($name -cnotin $expected -or $seen.ContainsKey($name) -or $entry.Length -ne $contents[$name].Length) {
                throw "Unexpected or modified archive entry '$name'."
            }
            $reader = $entry.Open()
            $bytes = [byte[]]::new($entry.Length)
            try { $reader.ReadExactly($bytes) } finally { $reader.Dispose() }
            $seen[$name] = Get-CompositionDigest $bytes
            if ($seen[$name] -cne (Get-CompositionDigest $contents[$name])) { throw "Portable input '$name' differs from the reviewed archive." }
        }
        if ($seen.Count -ne $expected.Count) { throw 'Incomplete composition archive.' }
    } finally {
        if ($archive) { $archive.Dispose() }
        $stream.Dispose()
        $proc.Dispose()
    }
    if ($utf8.GetString($contents['.gitattributes']).Trim() -cne '* -text') { throw 'Unexpected Git attributes.' }
    $workplace = Read-CompositionJson ($utf8.GetString($contents['workplace.json']))
    $definition = Read-CompositionJson ($utf8.GetString($contents['composition.json']))
    $recipe = Read-CompositionJson ($utf8.GetString($contents['recipes/solution.json']))
    $order = @(Get-CompositionOrder $workplace $definition)
    Assert-CompositionRecipe $recipe $definition
    if ($definition.workplaceSha256 -cne $seen['workplace.json'] -or $definition.recipeSha256 -cne $seen['recipes/solution.json']) {
        throw 'Unreviewed workplace or recipe projection.'
    }
    [pscustomobject]@{ Revision=$Revision; Workplace=$workplace; Definition=$definition; Order=$order; Recipe=$recipe; Files=$seen }
}
