[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LabRoot,
    [Parameter(Mandatory)][string]$WorkingDirectory,
    [Parameter(Mandatory)][string]$FilePath,
    [AllowEmptyCollection()][string[]]$ArgumentList = @(),
    [hashtable]$Environment = @{},
    [ValidateRange(1,86400)][int]$TimeoutSeconds = 600,
    [string]$StandardInput = '',
    [switch]$PassThru
)
. (Join-Path $PSScriptRoot 'Common.ps1')
$root = Get-LabRoot $LabRoot
$name = Get-LabIdentity $root
$sid = [Vaw.Lab.LabProcess]::Sid($name)
$cwd = Get-LabChild $root $WorkingDirectory
if (![IO.Directory]::Exists($cwd)) { throw 'Missing working directory.' }
$exe = Get-PlainLabPath $FilePath
if ([IO.Path]::GetExtension($exe) -ine '.exe') { throw 'Launch an executable directly.' }
$homePath = Get-LabChild $root "$root\Containment\Child"
$win = [Environment]::GetFolderPath('Windows')
$pf = [Environment]::GetFolderPath('ProgramFiles')
$x86 = [Environment]::GetFolderPath('ProgramFilesX86')
$system = [Environment]::GetFolderPath('System')
$trusted = @("$system\", "$pf\", "$x86\") | Where-Object {
    $exe.StartsWith($_,[StringComparison]::OrdinalIgnoreCase)
}
if (!$trusted) { [void](Get-LabChild $root $exe) }

# Construct every child variable from known roots. Windows derives the AppContainer
# Temp path from LOCALAPPDATA and its dedicated registered profile.
$toolPaths = @("$system", "$win", "$system\Wbem", "$pf\Git\cmd", "$pf\dotnet", $PSHOME)
foreach ($tool in 'pwsh','python','dotnet') {
    if ([IO.Directory]::Exists("$root\BuildInputs\$tool")) {
        $toolPaths = @((Get-LabChild $root "$root\BuildInputs\$tool")) + $toolPaths
    }
}
$variables = @{
    USERPROFILE=$homePath; HOME=$homePath; HOMEDRIVE=$homePath.Substring(0,2); HOMEPATH=$homePath.Substring(2)
    USERNAME='VawLab'; USERDOMAIN='VawLab'; COMPUTERNAME='VawLab'
    LOCALAPPDATA="$homePath\AppData\Local"; APPDATA="$homePath\AppData\Roaming"
    TEMP="$homePath\Scratch"; TMP="$homePath\Scratch"
    SystemRoot=$win; WINDIR=$win; SystemDrive=$win.Substring(0,2); ComSpec="$system\cmd.exe"
    PATH=($toolPaths -join ';'); PATHEXT='.COM;.EXE;.BAT;.CMD'; PROCESSOR_ARCHITECTURE='AMD64'
    NUMBER_OF_PROCESSORS=[Environment]::ProcessorCount.ToString()
    ProgramFiles=$pf; ProgramW6432=$pf; 'ProgramFiles(x86)'=$x86
    CommonProgramFiles="$pf\Common Files"; 'CommonProgramFiles(x86)'="$x86\Common Files"
    ProgramData=[Environment]::GetFolderPath('CommonApplicationData')
    GIT_CONFIG_NOSYSTEM='1'; GIT_ATTR_NOSYSTEM='1'; GIT_CONFIG_GLOBAL='NUL'; GIT_TERMINAL_PROMPT='0'
    GIT_ALLOW_PROTOCOL='file'; GCM_INTERACTIVE='never'; GIT_CONFIG_COUNT='4'
    GIT_CONFIG_KEY_0='core.hooksPath'; GIT_CONFIG_VALUE_0="$homePath\NoHooks"
    GIT_CONFIG_KEY_1='credential.helper'; GIT_CONFIG_VALUE_1=''
    GIT_CONFIG_KEY_2='commit.gpgsign'; GIT_CONFIG_VALUE_2='false'
    GIT_CONFIG_KEY_3='tag.gpgsign'; GIT_CONFIG_VALUE_3='false'
    DOTNET_CLI_HOME="$homePath\Cli"; DOTNET_CLI_TELEMETRY_OPTOUT='1'; DOTNET_NOLOGO='1'
    DOTNET_SKIP_FIRST_TIME_EXPERIENCE='1'; DOTNET_ADD_GLOBAL_TOOLS_TO_PATH='0'
    DOTNET_GENERATE_ASPNET_CERTIFICATE='false'; DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE='true'
    DOTNET_CLI_UI_LANGUAGE='en-US'; MSBUILDDISABLENODEREUSE='1'; UseSharedCompilation='false'
    NUGET_PACKAGES="$homePath\NuGet"; NUGET_HTTP_CACHE_PATH="$homePath\HTTP"; NUGET_SCRATCH="$homePath\Scratch"
    NUGET_PLUGINS_CACHE_PATH="$homePath\Cache"; NuGetAudit='false'
    POWERSHELL_TELEMETRY_OPTOUT='1'; POWERSHELL_UPDATECHECK='Off'; PSModuleAnalysisCachePath="$homePath\Cache\PSModuleAnalysisCache"
    VAW_SETUP_SETTINGS_DIR="$homePath\Settings"; XDG_CONFIG_HOME="$homePath\Settings"
    PYTHONNOUSERSITE='1'; PYTHONDONTWRITEBYTECODE='1'; PYTHONUTF8='1'; PIP_NO_INDEX='1'; PIP_CONFIG_FILE='NUL'
}
foreach ($k in $Environment.Keys) {
    $value = [string]$Environment[$k]
    if ($k -cnotmatch '^[a-zA-Z_][a-zA-Z0-9_]*$' -or $value.Contains([char]0) -or
        $k -match '(?i)token|secret|password|credential|private.key|proxy|authorization|^GIT_|^GH_|^AWS_|^AZURE_|^COMSPEC$') {
        throw "Unsafe lab variable '$k'."
    }
    if ($k -in 'PATH','INCLUDE','LIB','LIBPATH') {
        foreach($entry in $value.Split(';',[StringSplitOptions]::RemoveEmptyEntries)){
            $dir = Get-PlainLabPath $entry
            $known = @("$win\", "$pf\", "$x86\") | Where-Object {
                ($dir+'\').StartsWith($_,[StringComparison]::OrdinalIgnoreCase)
            }
            if (!$known) { [void](Get-LabChild $root $dir) }
        }
        if ($k -eq 'PATH') { $value += ';' + $variables.PATH }
    } elseif ($k -in 'NUGET_PACKAGES','NUGET_SCRATCH','NUGET_HTTP_CACHE_PATH','DOTNET_CLI_HOME','VAW_SETUP_SETTINGS_DIR','DOTNET_ROOT') {
        $value = Get-LabChild $root $value
    } elseif ($variables.ContainsKey($k)) {
        throw "A protected setting cannot be overridden. Received '$k'."
    }
    $variables[$k] = $value
}
$block = [string[]]@($variables.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
if ([Vaw.Lab.LabProcess]::Device('V:') -ne ('\??\'+$root)) { throw 'Lab alias is not present or points elsewhere.' }
$launchCwd = 'V:'+$cwd.Substring($root.Length)
$result = [Vaw.Lab.LabProcess]::Run($sid,$exe,$ArgumentList,$launchCwd,$block,$TimeoutSeconds,$StandardInput)
if ($PassThru) { return $result }
[Console]::Out.Write($result.StdOut)
[Console]::Error.Write($result.StdErr)
exit $result.ExitCode
