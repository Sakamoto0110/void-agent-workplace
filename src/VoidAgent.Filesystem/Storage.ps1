# Select a single state family. Never let a second copy silently shadow a live authority.
function Get-VawStateDirectory {
    param([Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][ValidateSet('Registry','Project','Selection')][string]$Kind)
    if (![IO.Path]::IsPathFullyQualified($Root)) { throw 'State requires an absolute root.' }
    $base = [IO.Path]::GetFullPath($Root)
    $legacy = Join-Path $base '.local'
    switch ($Kind) {
        Registry  { $next=Join-Path $base 'registry'; $anchor='activations.json' }
        Project   { $next=Join-Path $base 'state'; $anchor='activation.json' }
        Selection { $next=Join-Path $base 'installations'; $anchor='installation.json' }
    }
    $old = Test-Path -LiteralPath (Join-Path $legacy $anchor) -ErrorAction Stop
    $new = Test-Path -LiteralPath (Join-Path $next $anchor) -ErrorAction Stop
    if ($Kind -eq 'Selection') {
        # A maintenance hold can predate the selector or outlive it.
        $old = $old -or (Test-Path -LiteralPath (Join-Path $legacy 'maintenance-window.json'))
        $new = $new -or (Test-Path -LiteralPath (Join-Path $next 'maintenance-window.json'))
    }
    if ($old -and $new) { throw "Conflicting $Kind state in '$base'. Reconcile authorities before use." }
    if ($Kind -eq 'Project') {
        foreach ($folder in $legacy,$next) {
            if ((Test-Path -LiteralPath (Join-Path $folder 'project-setup.json')) -and
                !(Test-Path -LiteralPath (Join-Path $folder $anchor))) { throw "Orphan setup receipt in '$folder'." }
        }
    }
    if ($old) { return $legacy }
    return $next
}

function Get-VawProjectState([string]$Root) {
    Get-VawStateDirectory -Root (Join-Path $Root '.governance') -Kind Project
}
