# Remove fenced code while retaining line boundaries for both documentation readers.
# CommonMark fences use one character, and a closer is at least as long as its opener.
function Remove-VoidAgentMarkdownFences {
    param([AllowEmptyString()][string]$Text)
    $result = [Text.StringBuilder]::new()
    $character = ''
    $length = 0
    foreach ($line in [regex]::Split($Text, '\r\n?|\n')) {
        if ($length -gt 0) {
            if ($line -match '^ {0,3}(`{3,}|~{3,})[ \t]*$' -and
                $Matches[1][0].ToString() -ceq $character -and $Matches[1].Length -ge $length) {
                $length = 0
            }
            [void]$result.AppendLine()
        } elseif ($line -match '^ {0,3}(`{3,}|~{3,})(.*)$' -and
            ($Matches[1][0] -ne '`' -or -not $Matches[2].Contains('`'))) {
            $character = $Matches[1][0].ToString()
            $length = $Matches[1].Length
            [void]$result.AppendLine()
        } else { [void]$result.AppendLine($line) }
    }
    return $result.ToString()
}

# Read only the adopted, fence-stripped segment. Offsets are local character
# positions for parsing and must never be used as byte offsets into the file.
function Get-VoidAgentTrackingBlocks {
    param([string]$Text, [string]$Path, [bool]$RequireBlocks)
    $blocks = @{}
    $open = $null
    $tokens = '(?im)^(?:[^\S\r\n]*<!--[^\S\r\n]*vaw:(?:block|end)[^\r\n]*|##(?:[ \t]+[^\r\n]*)?|\*\*(?:Record ID|Work ID):\*\*[^\r\n]*)\r?$'
    foreach ($token in [regex]::Matches($Text, $tokens)) {
        $line = $token.Value.TrimEnd([char]13)
        if ($line -cmatch '^<!-- vaw:block id="([A-Za-z0-9][A-Za-z0-9._-]*)" -->$') {
            if ($open) { throw "$Path has nested tracking blocks." }
            $open = @{ Id = $Matches[1]; Heading = $token.Index + $token.Length + 1; End = $null }
        } elseif ($line -ceq '<!-- vaw:end -->') {
            if (-not $open) { throw "$Path has an unmatched block end." }
            if (-not $blocks.ContainsKey($open.Heading)) { throw "$Path needs a heading immediately after the block marker." }
            $open.End = $token.Index
            $open = $null
        } elseif ($line.StartsWith('##')) {
            if ($open) {
                if ($open.Heading -ne $token.Index -or $line -cnotmatch '^## [ \t]*\S') {
                    throw "$Path needs exactly one heading immediately after the block marker."
                }
                $blocks[$token.Index] = $open
            } elseif ($RequireBlocks) { throw "$Path requires explicit blocks for all entries." }
        } elseif ($line.StartsWith('**')) {
            if ($RequireBlocks -and -not $open) { throw "$Path has an identity outside a tracking block." }
        } else { throw "$Path has a malformed tracking block marker." }
    }
    if ($open) { throw "$Path has an unterminated tracking block." }
    return $blocks
}

function Get-VoidAgentMarkdownAnchors {
    param([AllowEmptyString()][string]$Text)
    $counts = @{}
    $clean = Remove-VoidAgentMarkdownFences $Text
    foreach ($heading in [regex]::Matches($clean, '(?m)^#{1,6}\s+(.+?)\s*#*\s*$')) {
        $label = [regex]::Replace($heading.Groups[1].Value, '\[([^\]]+)\]\([^)]+\)', '$1')
        $slug = [regex]::Replace($label.ToLowerInvariant(), '[^\w\- ]', '').Replace(' ', '-')
        if ($counts.ContainsKey($slug)) { $counts[$slug]++; $slug += '-' + $counts[$slug] }
        else { $counts[$slug] = 0 }
        $slug
    }
    foreach ($anchor in [regex]::Matches($clean, '<a\s+(?:id|name)=["'']([^"'']+)["'']')) {
        $anchor.Groups[1].Value
    }
}
