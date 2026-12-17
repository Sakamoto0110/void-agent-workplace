# Inert fixtures only. Executed by the isolated runner.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
$report=[ordered]@{}
try {
    $report.Pwsh = $PSVersionTable.PSVersion.ToString()
    $report.Python = (& python -I -B -c 'import sys;print(sys.version.split()[0])' | Out-String).Trim()
    $report.Git = (& git --version | Out-String).Trim()
    # Preseed HEAD so Git does not attempt creation by enumerating the denied C:\Users ancestor.
    [void][IO.Directory]::CreateDirectory("$pwd\fixture\.git")
    [IO.File]::WriteAllText("$pwd\fixture\.git\HEAD","ref: refs/heads/main"+[char]10)
    & git -C fixture init --quiet
    [IO.File]::WriteAllText("$pwd\fixture\sample.txt",'content')
    & git -C fixture add -- sample.txt
    & git -C fixture -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'Sample input'
    $report.LocalCommit = (& git -C fixture rev-parse HEAD | Out-String).Trim()
    [void][IO.Directory]::CreateDirectory("$pwd\remote.git")
    [IO.File]::WriteAllText("$pwd\remote.git\HEAD","ref: refs/heads/main"+[char]10)
    & git -C remote.git init --bare --quiet
    # Stock Git for Windows starts the MSYS shell for local transport. Its shared
    # kernel namespace is blocked by AppContainer. Transfer native Git objects.
    & git -C fixture bundle create ../transfer.bundle HEAD
    & git -C remote.git bundle verify ../transfer.bundle *> "$pwd\bundle.log"
    & git -C remote.git bundle unbundle ../transfer.bundle |Out-Null
    & git -C remote.git update-ref refs/heads/main $report.LocalCommit ('0' * $report.LocalCommit.Length)
    $report.RemoteCommit = (& git -C remote.git rev-parse HEAD | Out-String).Trim()
    if ($report.RemoteCommit -ne $report.LocalCommit) {throw 'Local round-trip failed'}
} catch { $report.GitFailure = ($_|Out-String) }
try {
    $report.Dotnet = (& dotnet --version|Out-String).Trim()
    $project = '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net10.0</TargetFramework></PropertyGroup></Project>'
    [IO.File]::WriteAllText("$pwd\Example.csproj",$project)
    [IO.File]::WriteAllText("$pwd\Program.cs",'System.Console.WriteLine("managed-ok");')
    [IO.File]::WriteAllText("$pwd\NuGet.Config",'<configuration><packageSources><clear /></packageSources></configuration>')
    & dotnet restore Example.csproj --configfile NuGet.Config --disable-parallel -v:q *> "$pwd\restore.log"
    & dotnet build Example.csproj --no-restore -c Release -m:1 -p:UseSharedCompilation=false -v:q *> "$pwd\build.log"
    $report.ManagedRun = (& dotnet bin/Release/net10.0/Example.dll | Out-String).Trim()
    if ($report.ManagedRun -ne 'managed-ok') {throw 'Managed executable failed'}
} catch { $report.ManagedFailure=($_|Out-String) }
try {
    $tools = "$env:ProgramFiles\Microsoft Visual Studio\18\Community"
    $msvc = (Get-ChildItem "$tools\VC\Tools\MSVC" -Directory|Sort-Object Name -Descending|Select-Object -First 1).FullName
    $kit = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')+'\Windows Kits\10'
    $version = (Get-ChildItem "$kit\Include" -Directory|Sort-Object Name -Descending|Select-Object -First 1).Name
    $env:INCLUDE="$msvc\include;$kit\Include\$version\ucrt;$kit\Include\$version\shared;$kit\Include\$version\um;$kit\Include\$version\winrt"
    $env:LIB="$msvc\lib\x64;$kit\Lib\$version\ucrt\x64;$kit\Lib\$version\um\x64"
    $env:PATH="$msvc\bin\Hostx64\x64;$kit\bin\$version\x64;"+$env:PATH
    $cmake = "$tools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
    $report.CMake = (& $cmake --version | Select-Object -First 1)
    [IO.File]::WriteAllText("$pwd\Example.cpp",'#include <stdio.h>' + [char]10 + 'int main(){puts("native-ok");return 0;}')
    & cl.exe /nologo /EHsc /Fe:Example.exe Example.cpp *> "$pwd\native.log"
    $report.NativeRun = (& .\Example.exe | Out-String).Trim()
    if ($report.NativeRun -ne 'native-ok') {throw 'Native executable failed'}
} catch { $report.NativeFailure=($_|Out-String) }
$report|ConvertTo-Json -Compress
if (@($report.Keys | Where-Object { $_ -match 'Failure$' }).Count -gt 0) {exit 1}
