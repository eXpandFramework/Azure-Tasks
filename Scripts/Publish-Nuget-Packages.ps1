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
$packageFiles=@(Get-ChildItem $nugetPath -Filter *.nupkg -Recurse -ErrorAction SilentlyContinue)
if ($packageFiles.Count -eq 0) {
    # A publish that pushes nothing used to report success, so the feed kept no
    # copy of the version and only the release watch noticed. Refuse instead, and
    # say what the extraction left behind so the next run names the cause.
    $left=@(Get-ChildItem $nugetPath -Recurse -ErrorAction SilentlyContinue | Select-Object -First 20 -ExpandProperty FullName)
    $download=@(Get-ChildItem $Root -Recurse -Filter *.zip -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
    throw "Publish refused: no *.nupkg under $nugetPath. Artifact archive: $artifact. Left after extraction: $($left -join ', '). Downloaded zips: $($download -join ', ')"
}
"packages found: $($packageFiles.Count)"

# The publish function in the XpandPwsh module builds its list by matching the
# text nuget prints for the folder, with a pattern that stops after the third
# version number. A revisional build therefore listed nothing, the push loop ran
# over an empty list and the job still reported success. The listing is read here
# instead, with the revision allowed the way the module's own file-name reader
# allows it, and every entry is resolved to a file that is really in the folder.
$nuget=Get-NugetPath
$listingPattern='> (\S+) \| (\d+\.\d+\.\d+(\.\d+)?) \|'
$byName=@{}
$packageFiles | ForEach-Object { $byName[$_.BaseName]=$_ }
$listing=(& $nuget search -source "$nugetPath" -take 1000 2>&1 | Out-String)
$packages=@([regex]::Matches($listing,$listingPattern) | ForEach-Object {
    $id=$_.Groups[1].Value
    $version=$_.Groups[2].Value
    $file=$byName["$id.$version"]
    if (!$file) {
        throw "Publish refused: nuget listed $id version $version but no $id.$version.nupkg is under $nugetPath."
    }
    [PSCustomObject]@{ Id = $id; Version = $version; File = $file }
})
if ($packages.Count -ne $packageFiles.Count) {
    throw "Publish refused: nuget listed $($packages.Count) package(s) but $($packageFiles.Count) package file(s) are under $nugetPath; the listing and the folder must agree before anything is pushed."
}

# A Release build must not push here. nuget.org capped API keys at 30 days and
# verifies a keyless publish only from GitHub Actions or GitLab, so the key this
# script holds cannot reach nuget.org for long: on 2026-12-10 it answered 403
# "the specified API key has expired" on the first of 58 packages, and renewing
# a key by hand every month is not a release process. The packages still travel.
# They are published to the build as an artifact, the release pipeline attaches
# them to the release, and the repository's GitHub workflow publishes them from
# there with a one-hour key it never stores.
#
# This stands still on a RELEASE only. A Lab publish pushes to the eXpand server,
# which presents no GitHub identity and has no such cap, so it keeps pushing with
# the key below exactly as before.
if ($build.definition.Name -eq 'Xpand-Release') {
    "pushed: 0 (no push from this pipeline: the GitHub workflow publishes $version from the release's Nupkg zip)"
    return
}
Write-HostFormatted "Publishing" -Section
$alreadyOnFeed=@($packages | Select-Object -ExpandProperty Id | Get-NugetPackageSearchMetadata -Source $publishNugetFeed)
$alreadyOnFeed=@($alreadyOnFeed | Get-NugetPackageMetadataVersion)
$needPush=@($packages | Where-Object {
        $package=$_
        !($alreadyOnFeed | Where-Object { $_.Name -eq $package.Id -and $_.Version -eq $package.Version })
    })
"listed: $($packages.Count) already on the feed: $($packages.Count - $needPush.Count) to push: $($needPush.Count)"
foreach ($package in $needPush) {
    Write-Output "Pushing $($package.File.FullName) in $publishNugetFeed"
    & $nuget Push "$($package.File.FullName)" -ApiKey $NugetApiKey -source $publishNugetFeed -NonInteractive -SkipDuplicate
    if ($LASTEXITCODE -ne 0) {
        throw "Publish failed: nuget exited with code $LASTEXITCODE while pushing $($package.File.FullName)."
    }
}
"pushed: $($needPush.Count)"
# Write-HostFormatted "Publishing finished" -Section
# Connect-Az $AzApoPowerSHellScriptsSecret $AzPowerShellScriptsApplicationId $AzApoTenantId

# Get-AzWebApp -Name XpandNugetStats|Restart-AzWebApp
# $c=[System.Net.WebClient]::new()
# $c.DownloadString("https://github.com/eXpandFramework/Reactive.XAF")|Out-Null