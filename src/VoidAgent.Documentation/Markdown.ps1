# Remove fenced code while retaining line boundaries for both documentation readers.
# CommonMark fences use one character, and a closer is at least as long as its opener.
function Remove-VoidAgentMarkdownFences {
    param([AllowEmptyString()][string]$Text)
    $result = [Text.StringBuilder]::new()
    $character = ''
    $length = 0
    foreach ($line in [regex]::Split($Text, '\r?\n')) {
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
