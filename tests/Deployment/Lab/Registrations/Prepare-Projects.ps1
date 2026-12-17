$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-StrictMode -Version Latest
. "$PSScriptRoot\Require-Lab.ps1"

function Initialize-RegistrationFixture([string]$Path, [string[]]$Files) {
    if (!(Test-Path -LiteralPath "$Path\.git")) {
        $null = [IO.Directory]::CreateDirectory("$Path\.git")
        [IO.File]::WriteAllText("$Path\.git\HEAD", 'ref: refs/heads/main' + [char]10)
        git -C $Path init --quiet --template=
        git -C $Path config --local user.name 'VAW deployment fixture'
        git -C $Path config --local user.email 'fixture@example.invalid'
        git -C $Path config --local core.autocrlf false
        git -C $Path add -- @Files
        git -C $Path commit --quiet -m 'Prepare isolated deployment qualification fixture'
    }
    if ((git -C $Path branch --show-current) -cne 'main') { throw "Unexpected fixture branch at $Path." }
    $tracked = @(git -C $Path ls-files)
    if (Compare-Object $tracked $Files) { throw "Unexpected fixture contents at $Path." }
    $exclusions = "$Path\.git\info\exclude"
    $null = [IO.Directory]::CreateDirectory("$Path\.git\info")
    if (!(Test-Path -LiteralPath $exclusions)) {
        [IO.File]::WriteAllLines($exclusions, [string[]]@('/.governance/', '/.agents/', '/.claude/', '/bin/', '/obj/'))
    }
    [ordered]@{ path = $Path; commit = (git -C $Path rev-parse HEAD); files = $tracked }
}

$solo = 'V:\StandaloneProject'
$client = 'V:\PixieEngineWorkspace\PixieEngine_ConsumerTests\sdk-consumer'
if (!(Test-Path -LiteralPath "$solo\Program.cs")) {
    if (Get-ChildItem -LiteralPath $solo -Force) { throw 'Unexpected standalone content.' }
    [IO.File]::WriteAllText("$solo\StandaloneProject.csproj", @'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net10.0</TargetFramework>
    <ImplicitUsings>enable</ImplicitUsings>
    <Version>1.0.0</Version>
    <NuGetAudit>false</NuGetAudit>
  </PropertyGroup>
</Project>
'@)
    [IO.File]::WriteAllText("$solo\Program.cs", @'
static string Describe(string member) => $"Ready for delivery of {member.Trim()}.";
if (args.SequenceEqual(new[] { "--self-test" }))
{
    if (Describe(" candidate ") != "Ready for delivery of candidate.") return 1;
    Console.WriteLine("Standalone smoke passed");
    return 0;
}
Console.WriteLine(Describe("standalone"));
return 0;
'@)
}
$receipt = [ordered]@{
    standalone = Initialize-RegistrationFixture $solo @('Program.cs','StandaloneProject.csproj')
    sdk = Initialize-RegistrationFixture $client @('CMakeLists.txt','main.cpp')
}
$receipt | ConvertTo-Json -Depth 6
