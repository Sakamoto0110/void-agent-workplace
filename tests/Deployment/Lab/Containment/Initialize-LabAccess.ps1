# Run host-side before any child can execute. All ACL changes are inside the lab.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LabRoot,
    [string[]]$Paths = @(),
    [string[]]$ReadOnlyPaths = @(),
    [string[]]$ReplacementFilePaths = @()
)
. (Join-Path $PSScriptRoot 'Common.ps1')
$root = Get-LabRoot $LabRoot
$device=[Vaw.Lab.LabProcess]::Device('V:')
if ($device -and $device -ne ('\??\'+$root)) { throw 'V: is already occupied.' }
$control = "$root\Containment"
if (![IO.Path]::Exists($control)) { [void][IO.Directory]::CreateDirectory($control) }
$control = Get-PlainLabPath $control
if (![IO.Path]::Exists("$control\identity.txt")) {
    $id = 'Vaw.DeploymentLab.' + [guid]::NewGuid().ToString('N')
    $record = [IO.File]::Open("$control\identity.txt",'CreateNew','Write','None')
    try { $record.Write([Text.Encoding]::UTF8.GetBytes($id)); $record.Flush($true) }
    finally { $record.Dispose() }
}
$name = Get-LabIdentity $root
$sid = [Security.Principal.SecurityIdentifier]::new([Vaw.Lab.LabProcess]::Register($name))
$homePath = "$control\Child"
if (![IO.Path]::Exists($homePath)) { [void][IO.Directory]::CreateDirectory($homePath) }
$homePath = Get-LabChild $root $homePath
$rules = @{}
foreach ($d in ($Paths + $homePath)) { $rules[(Get-LabChild $root $d)] = 'Modify' }
foreach ($d in $ReadOnlyPaths) {
    $d = Get-LabChild $root $d
    if ($rules.ContainsKey($d)) { throw 'Conflicting access requests.' }
    $rules[$d] = 'ReadAndExecute'
}
foreach ($d in $rules.Keys) {
    if (![IO.Directory]::Exists($d)) { throw "Missing laboratory directory '$d'." }
    foreach ($parent in $rules.Keys) {
        if ($d.StartsWith($parent+'\',[StringComparison]::OrdinalIgnoreCase) -and $rules[$d] -ne $rules[$parent]) {
            throw 'Conflicting parent and child permissions.'
        }
    }
    [Vaw.Lab.LabProcess]::CheckGrantTree($d)
}
$replacement = @(foreach ($dir in $ReplacementFilePaths) {
    $dir = Get-LabChild $root $dir
    $relative = $dir.Substring($root.Length + 1)
    if ($relative -notmatch '^(VAW\\registry|(StandaloneProject|PixieEngineWorkspace)(\\[^\\]+)*\\\.governance\\state|Containment\\Child\\[^\\]+)$' -or
        ![IO.Directory]::Exists($dir) -or !@($rules.Keys | Where-Object {
            $rules[$_] -eq 'Modify' -and ($dir+'\').StartsWith($_+'\',[StringComparison]::OrdinalIgnoreCase)
        }).Count) {
        throw 'Replacement permissions require a private writable registry or state directory.'
    }
    $dir
})
foreach ($d in @($root, $control)) {
    $acl=Get-Acl -LiteralPath $d
    $acl.SetAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'ReadAndExecute','None','None','Allow'))
    Set-Acl -LiteralPath $d -AclObject $acl
}
foreach ($d in $rules.Keys) {
    $acl = Get-Acl -LiteralPath $d
    if ($rules[$d] -eq 'ReadAndExecute' -and @($acl.GetAccessRules($false,$true,[Security.Principal.SecurityIdentifier]) |
        Where-Object { $_.IdentityReference -eq $sid -and ($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Write) }).Count) {
        throw 'A parent already grants write access. Select disjoint roots.'
    }
    $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid,$rules[$d],'ContainerInherit,ObjectInherit','None','Allow')
    $acl.SetAccessRule($rule)
    Set-Acl -LiteralPath $d -AclObject $acl
}
# File.Replace requests WRITE_DAC to preserve the destination ACL. Grant this
# only on files in explicitly named lab state trees, never on their directories.
foreach ($d in $replacement) {
    $acl = Get-Acl -LiteralPath $d
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $sid,'ChangePermissions','ObjectInherit','InheritOnly','Allow'))
    Set-Acl -LiteralPath $d -AclObject $acl
}
foreach ($dir in 'AppData\Roaming','AppData\Local','NuGet','HTTP','Scratch','Cli','Settings','NoHooks','Cache') {
    $folder = "$homePath\$dir"
    [void][IO.Directory]::CreateDirectory($folder)
    [void](Get-LabChild $root $folder)
}
$acTemp = "$homePath\AppData\Local\Packages\$name\AC\Temp"
[void][IO.Directory]::CreateDirectory($acTemp)
[void](Get-LabChild $root $acTemp)
if (!$device) {
    & "$env:SystemRoot\System32\subst.exe" V: $root
    if ($LASTEXITCODE -ne 0) { throw 'Cannot reserve the transient laboratory drive.' }
}
if ([Vaw.Lab.LabProcess]::Device('V:') -ne ('\??\'+$root)) { throw 'Laboratory alias did not resolve correctly.' }
[pscustomobject]@{ Profile=$name; Sid=$sid.Value; Access=$rules; ReplacementFiles=$replacement }
