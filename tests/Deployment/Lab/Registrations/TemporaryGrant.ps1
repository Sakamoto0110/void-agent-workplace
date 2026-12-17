function Invoke-PrivateRegistration([string[]]$Roots,[scriptblock]$Operation) {
    # File.Replace in VAW 0.17 copies DACLs and needs WRITE_DAC on its
    # temporary replacement files. Scope the grant to direct files only.
    $grant = [Security.AccessControl.FileSystemAccessRule]::new(
        $sid,'ChangePermissions','ObjectInherit','InheritOnly,NoPropagateInherit','Allow')
    $before = [ordered]@{}
    $during = [ordered]@{}
    $after = [ordered]@{}
    $sentinels = @($lab,"$lab\Containment","$lab\BuildInputs","$lab\Evidence","$lab\VAW\policies")
    function Test-AccessBoundary([string[]]$Paths=$sentinels) {
        foreach ($sentinel in $Paths) {
            $acl = Get-Acl -LiteralPath (Get-PlainLabPath $sentinel)
            foreach ($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
                if ($rule.IdentityReference -eq $sid -and $rule.AccessControlType -eq 'Allow' -and
                    ($rule.FileSystemRights -band [Security.AccessControl.FileSystemRights]::ChangePermissions)) {
                    throw "Unexpected WRITE_DAC on $sentinel."
                }
            }
        }
    }
    Test-AccessBoundary
    try {
        foreach ($path in $Roots) {
            $target = Get-LabChild $lab $path
            if ($target -ne "$lab\VAW\registry" -and !$target.EndsWith('\.governance\state')) { throw 'Invalid grant scope.' }
            [Vaw.Lab.LabProcess]::CheckGrantTree($target)
            Test-AccessBoundary @($target)
            $acl = Get-Acl -LiteralPath $target
            $before[$target] = $acl.Sddl
            $acl.AddAccessRule($grant)
            Set-Acl -LiteralPath $target -AclObject $acl
            $during[$target] = (Get-Acl -LiteralPath $target).Sddl
        }
        Test-AccessBoundary
        & $Operation
    } finally {
        $failed = @()
        foreach ($target in $before.Keys) {
            try {
                $acl = Get-Acl -LiteralPath (Get-LabChild $lab $target)
                $acl.RemoveAccessRuleSpecific($grant)
                Set-Acl -LiteralPath $target -AclObject $acl
                $after[$target] = (Get-Acl -LiteralPath $target).Sddl
                if ($before[$target] -cne $after[$target]) { $failed += $target }
                Test-AccessBoundary @(Get-ChildItem -LiteralPath $target -Force -File | ForEach-Object FullName)
            } catch { $failed += $target }
        }
        [ordered]@{ sid=$sid.Value; sentinels=$sentinels; before=$before; during=$during; after=$after; failures=$failed } |
            ConvertTo-Json -Depth 5 | Out-File -LiteralPath "$receipt\acl-$runId.json" -NoClobber
        if ($failed.Count) { throw "Failed to restore ACLs on $($failed -join ', ')." }
        Test-AccessBoundary
    }
}
