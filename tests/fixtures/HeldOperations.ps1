# Compare all entries of a synthetic fixture across a refused operation.
# Include empty directories and links, without reading through reparse points.
function Get-HeldFixtureSnapshot([string]$Root) {
    $entries = foreach ($item in Get-ChildItem -LiteralPath $Root -Force -Recurse | Sort-Object FullName) {
        $content = if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $item.LinkTarget
        } elseif (!$item.PSIsContainer) {
            (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
        }
        '{0}|{1}|{2}' -f $item.FullName, $item.Attributes, $content
    }
    return $entries -join [Environment]::NewLine
}
