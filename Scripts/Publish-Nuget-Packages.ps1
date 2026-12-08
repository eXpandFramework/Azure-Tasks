param(
    $AzureToken=$env:AzureToken,
    $Root="$env:TEMP\PublishNugetPackages\",
    $NugetApiKey=$env:NugetApiKey,
    $AzApoPowerSHellScriptsSecret=$env:AzApoSecret,
    $AzPowerShellScriptsApplicationId=$env:AzPowerShellScriptsApplicationId,
    $AzApoTenantId=$env:AzApoTenantId
)
$env:AzureToken=$AzureToken
$env:AzOrganization="eXpandDevOps"
$env:AzProject="eXpandFramework"
New-Item $Root -ItemType Directory -Force
$ErrorActionPreference="stop"
$yaml = @"
- Name: XpandPwsh
  Version: 1.221.0.19
"@
& "$PSScriptRoot\Install-Module.ps1" $yaml
. "$PSScriptRoot\Get-AzArtifactWithRetry.ps1"

$publishNugetFeed = Get-PackageFeed -Xpand


$labBuild=Get-AzBuilds -Definition Xpand-Lab -Result succeeded -Status completed |Select-Object -First 1
$releaseBuild=Get-AzBuilds -Definition Xpand-Release -Result succeeded -Status completed |Select-Object -First 1
$labBuild.buildNumber
$releaseBuild.BuildNumber
$version = $labBuild.BuildNumber
$build=$labBuild
if (([version]$releaseBuild.buildNumber -gt [version]$labBuild.buildNumber)){
    $version = $releaseBuild.BuildNumber
    $build=$releaseBuild
    $publishNugetFeed = Get-PackageFeed -Nuget            
}
"version=$version"        
"publishNugetFeed=$publishNugetFeed"
Set-VsoVariable build.updatebuildnumber $version
$nugetPath="$Root"
$nugetPath+="nugets"
Remove-Item $nugetPath -Force -Recurse -ErrorAction SilentlyContinue
New-Item $nugetPath -ItemType Directory -ErrorAction SilentlyContinue
$artifact=Get-AzArtifactWithRetry -BuildId $build.id -Outpath $nugetPath 

# $files = Get-ChildItem $artifact.FullName  -Recurse -File | Select-Object -ExpandProperty FullName
# $a = Get-VSTeamBuildArtifact -Id $build.id -ProjectName eXpandFramework -ErrorAction Continue
# $uri="$($a.resource.downloadUrl)"
# "uri=$uri"
# $c=New-Object System.net.WebClient
# $c.DownloadFile($uri,"$Root\artifact.zip")
# Expand-7Zip "$Root\artifact.zip"  "$Root\artifacts" 
# Expand-7Zip "$Root\artifacts\Xpand.v$version\Nupkg-$version.zip"  $nugetPath 

$artifact=Get-ChildItem $artifact *nupkg* -Recurse
Expand-Archive $artifact $nugetPath
$published=@(Get-ChildItem $nugetPath -Filter *.nupkg -Recurse -ErrorAction SilentlyContinue)
if ($published.Count -eq 0) {
    # A publish that pushes nothing used to report success, so the feed kept no
    # copy of the version and only the release watch noticed. Refuse instead, and
    # say what the extraction left behind so the next run names the cause.
    $left=@(Get-ChildItem $nugetPath -Recurse -ErrorAction SilentlyContinue | Select-Object -First 20 -ExpandProperty FullName)
    $download=@(Get-ChildItem $Root -Recurse -Filter *.zip -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
    throw "Publish refused: no *.nupkg under $nugetPath. Artifact archive: $artifact. Left after extraction: $($left -join ', '). Downloaded zips: $($download -join ', ')"
}
"packages found: $($published.Count)"
# $nuget=Get-NugetPath
# & $nuget List -Source "$nugetPath"
Write-HostFormatted "Publishing" -Section
Publish-NugetPackage -NupkgPath "$nugetPath" -Source $publishNugetFeed -ApiKey $NugetApiKey -Verbose
# Write-HostFormatted "Publishing finished" -Section
# Connect-Az $AzApoPowerSHellScriptsSecret $AzPowerShellScriptsApplicationId $AzApoTenantId

# Get-AzWebApp -Name XpandNugetStats|Restart-AzWebApp
# $c=[System.Net.WebClient]::new()
# $c.DownloadString("https://github.com/eXpandFramework/Reactive.XAF")|Out-Null