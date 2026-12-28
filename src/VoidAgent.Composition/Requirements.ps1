# Verify each package independently. Equal names or versions do not imply
# identical contents. Only a collision at the same physical path conflicts.
function Get-CompositionPackages {
    param([string]$Root, $Definition, $Members, [string]$Mode)
    $verified = @{}
    $paths = @{}
    foreach ($claim in $Definition.packages) {
        $manifest = $claim.manifest
        $digest = $claim.sha256
        $selector = $null
        $pin = $null
        if ($claim.Contains('selector')) {
            $selector = Assert-VawSolutionPath $Members[$claim.consumer] $claim.selector
            $pin = Read-CompositionJson ([IO.File]::ReadAllText($selector))
            Assert-CompositionName $pin.productVersion '^\d+(\.\d+){1,3}\z'
            foreach ($field in $pin.catalogSha256,$pin.sdkId) { Assert-CompositionName $field '^[a-f0-9]{64}\z' }
            $base = $manifest -creplace '/[0-9.]+/[0-9a-f]{8}-[0-9a-f]{8}/sdk\.json\z',''
            if ($base -ceq $manifest) { throw 'Expected a versioned SDK selector.' }
            $digest = $pin.catalogSha256
            $manifest = "$base/$($pin.productVersion)/$($pin.sdkId.Substring(0,8))-$($digest.Substring(0,8))/sdk.json"
        }
        $drift = $manifest -cne $claim.manifest -or $digest -cne $claim.sha256
        if ($drift -and $Mode -eq 'qualified') { throw "Changed package pin for '$($claim.consumer)'." }
        $path = Assert-VawSolutionPath $Root $manifest
        if ($paths.ContainsKey($path) -and $paths[$path] -cne $digest) { throw 'Incompatible requirements for a shared package path.' }
        $paths[$path] = $digest
        $cacheKey = $path
        if ($claim.Contains('consumerInputs')) {
            $cacheKey += "|" + $claim.consumer + "|" + (Get-CompositionObjectDigest $claim.consumerInputs)
        }
        if (!$verified.ContainsKey($cacheKey)) {
            $lease = [VoidAgent.CompositionLease]::Open($path,$false,16MB)
            try {
                if (!$lease -or $lease.Stamp.Split(':')[-1] -ne $digest) { throw "Package digest mismatch at '$manifest'." }
                $data = ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($lease.ReadBytes())) -AsHashtable -DateKind String
            } finally { if ($lease) { $lease.Dispose() } }
            $base = [IO.Path]::GetDirectoryName($path)
            $entries = @{}
            if ($data.files -is [Collections.IDictionary]) {
                foreach ($key in $data.files.Keys) { $entries.Add($key,$data.files[$key]) }
                if ($data.Contains('graphSha256')) { $entries.Add('graph.json',$data.graphSha256) }
            } elseif ($data.files -is [array]) {
                foreach ($record in $data.files) { $entries.Add($record.path,$record.sha256) }
                if ($data.Contains('profiles')) {
                    foreach ($profile in $data.profiles) {
                        if ($entries.ContainsKey($profile.manifest) -and $entries[$profile.manifest] -cne $profile.manifestSha256) {
                            throw 'Conflicting package profile hashes.'
                        }
                        $entries[$profile.manifest] = $profile.manifestSha256
                    }
                }
            }
            if (!$entries.Count) { throw "No content pins in '$manifest'." }
            if ($claim.Contains('consumerInputs')) {
                foreach ($name in $claim.consumerInputs.Keys) {
                    if ($name -cnotin $entries.Keys) { throw 'Consumer mapping has no matching digest.' }
                }
            }
            foreach ($key in $entries.Keys) {
                Assert-CompositionRelative $key
                Assert-CompositionName $entries[$key] '^[a-f0-9]{64}\z'
                if ($claim.Contains('consumerInputs') -and $claim.consumerInputs.Contains($key)) {
                    $member = $Members[$claim.consumer]
                    $relative = $claim.consumerInputs[$key]
                    $item = Assert-VawSolutionPath $member $relative
                    $tracked = & git --no-optional-locks --no-lazy-fetch --literal-pathspecs -C $member ls-files -v -- $relative
                    if ($LASTEXITCODE -or $tracked -cne "H $relative") { throw 'Consumer package input must be tracked.' }
                } else {
                    $item = Assert-VawSolutionPath $base $key
                }
                if ((Get-CompositionStamp $item).Split(':')[-1] -ne $entries[$key]) {
                    throw "Package content differs at '$manifest' / '$key'."
                }
            }
            $verified[$cacheKey] = @{ Data=$data; Count=$entries.Count }
        }
        $result = $verified[$cacheKey]
        if ($pin -and ($pin.sdkId -cne $result.Data.sdkId -or $pin.productVersion -cne $result.Data.productVersion)) {
            throw 'SDK manifest identity differs from the consumer selection.'
        }
        [pscustomobject]@{
            Consumer=$claim.consumer; Package=$claim.id; Manifest=$manifest
            Sha256=$digest; Files=$result.Count; Drift=$drift
        }
    }
}

function Get-CompositionMemberMap($Composition, $Observed, [string]$Mode) {
    $roots = [ordered]@{}
    if ($Observed.Count -ne $Composition.Definition.sources.Count) { throw 'Unexpected member count.' }
    foreach ($source in $Composition.Definition.sources) {
        $found = @($Observed | Where-Object Id -CEQ $source.id)
        if ($found.Count -ne 1 -or $found[0].Remote -cne $source.repository -or $found[0].Folder -cne $source.folder) {
            throw "Source identity mismatch for '$($source.id)'."
        }
        if ($Mode -eq 'qualified' -and ($found[0].Dirty -or $source.commit -cne $found[0].Commit)) {
            throw "Qualified mode requires a clean checkout at the reviewed commit for '$($source.id)'."
        }
        $roots.Add($source.id,$found[0].Root)
    }
    $roots
}

function Assert-CompositionInputs($Solution, $Members, $Recipe, [string]$RecipePath) {
    # A clean Git status alone cannot see ignored additions or paths hidden
    # by assume-unchanged and skip-worktree. A generated integration must not
    # silently require an extra local source on the next machine.
    $skip = @{}
    foreach ($spec in $Recipe.managed) {
        if ($spec['verifyFileHash']) {
            $skip.Add([IO.Path]::GetFullPath($spec.verifyFileHash.properties,$Members[$spec.member]),$true)
        }
    }
    $sdk = Join-Path $Solution.WorkspaceRoot 'SDKs'
    $paths = @($Solution.Inputs.Keys | Where-Object {
        $_ -ne $RecipePath -and !$skip.ContainsKey($_) -and !$_.StartsWith("$sdk\",[StringComparison]::OrdinalIgnoreCase)
    })
    $matched = 0
    foreach ($rootPath in $Members.Values) {
        $files = @(foreach ($file in $paths) {
            if ($file.StartsWith("$rootPath\",[StringComparison]::OrdinalIgnoreCase)) {
                [IO.Path]::GetRelativePath($rootPath,$file).Replace('\','/')
            }
        })
        if (!$files.Count) { throw 'Missing tracked solution inputs for a member.' }
        $listing = @(& git --no-optional-locks --no-lazy-fetch --literal-pathspecs -C $rootPath ls-files -v -- @files)
        if ($LASTEXITCODE) { throw 'Cannot inspect source input ownership.' }
        foreach ($file in $files) {
            if ("H $file" -cnotin $listing) { throw "Untracked or masked solution input '$file'." }
        }
        $matched += $files.Count
    }
    if ($matched -ne $paths.Count) { throw 'Solution inputs extend beyond their declared owners.' }
}
