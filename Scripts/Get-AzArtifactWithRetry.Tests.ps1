#!/usr/bin/env pwsh
# Behavior contract for the artifact download retry.
# Run: pwsh -NoProfile -File Scripts\Get-AzArtifactWithRetry.Tests.ps1
#
# Only Get-AzArtifact is stubbed (Azure's own command, unreachable from here). Everything
# else - the classifier, the retry loop, the archive cleanup, the rethrow - is shipped code.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. "$PSScriptRoot\Get-AzArtifactWithRetry.ps1"

$script:passed = 0
$script:failed = 0
$script:attempts = 0
$script:attemptHandler = $null
$script:lastArguments = $null
$script:zipsSeenOnRetry = -1

function Get-AzArtifact {
    # The stub declares exactly the four parameters the wrapper may forward. A fifth one coming
    # out of the wrapper fails parameter binding here, which is what makes the forwarding proof real.
    param(
        [int]$BuildId,
        [string]$Outpath,
        [string]$ArtifactName,
        [switch]$NoExpandArchive
    )
    $script:attempts++
    $script:lastArguments = @{
        BuildId         = $BuildId
        Outpath         = $Outpath
        ArtifactName    = $ArtifactName
        NoExpandArchive = [bool]$NoExpandArchive
        Attempt         = $script:attempts
    }
    & $script:attemptHandler $script:lastArguments
}

function New-CaseDirectory {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("azartifact-" + [guid]::NewGuid().ToString("N"))
    New-Item -Path $path -ItemType Directory -Force | Out-Null
    $path
}

function New-ConnectionFault {
    # A real transport failure: WebClient asked for a closed local port.
    $client = [System.Net.WebClient]::new()
    try {
        $target = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString("N") + '.zip')
        $client.DownloadFile('http://127.0.0.1:1/artifact.zip', $target)
    }
    finally {
        $client.Dispose()
    }
    throw 'the connection fault did not fire'
}

function New-SslDownloadFault {
    # The exact shape build 36140 logged: MethodInvocationException wrapping the SSL WebException.
    $inner = [System.Net.WebException]::new('The SSL connection could not be established, see inner exception.')
    [System.Management.Automation.MethodInvocationException]::new('Exception calling "DownloadFile" with "2" argument(s): "The SSL connection could not be established, see inner exception."', $inner)
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Because)
    if ($Expected -ne $Actual) {
        throw "$Because -- expected [$Expected], got [$Actual]"
    }
}

function Assert-True {
    param([bool]$Condition, [string]$Because)
    if (-not $Condition) {
        throw $Because
    }
}

function Invoke-Case {
    param([string]$Name, [scriptblock]$Body)
    $script:attempts = 0
    $script:attemptHandler = $null
    $script:lastArguments = $null
    $script:zipsSeenOnRetry = -1
    try {
        & $Body
        $script:passed++
        Write-Host "PASS  $Name"
    }
    catch {
        $script:failed++
        Write-Host "FAIL  $Name -- $($_.Exception.Message)"
    }
}

Invoke-Case 'T1 a transient download fault is retried and the artifact path comes back' {
    $dir = New-CaseDirectory
    try {
        $script:attemptHandler = {
            param($attempt)
            if ($attempt.Attempt -eq 1) { New-ConnectionFault }
            $zip = Join-Path $attempt.Outpath 'Xpand.v26.1.601.0.zip'
            Set-Content -Path $zip -Value 'nupkgs'
            $zip
        }
        $result = Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -DelaysSeconds @(0, 0)
        Assert-Equal (Join-Path $dir 'Xpand.v26.1.601.0.zip') $result 'the path from the second attempt is returned'
        Assert-Equal 2 $script:attempts 'a transport fault costs exactly one more attempt'

        $script:attempts = 0
        $script:attemptHandler = {
            param($attempt)
            if ($attempt.Attempt -eq 1) {
                throw [System.Net.Http.HttpRequestException]::new('Response status code does not indicate success: 503 (Service Unavailable).', [System.Exception]::new('unavailable'), [System.Net.HttpStatusCode]::ServiceUnavailable)
            }
            Join-Path $attempt.Outpath 'Xpand.v26.1.601.0.zip'
        }
        $result = Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -DelaysSeconds @(0)
        Assert-True ($result -like '*Xpand.v26.1.601.0.zip') 'a 503 is transient and the retry result comes back'
        Assert-Equal 2 $script:attempts 'a 503 costs exactly one more attempt'
    }
    finally {
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Case 'T2 the SSL failure text from build 36140 is classified transient and retried' {
    $dir = New-CaseDirectory
    try {
        $script:attemptHandler = {
            param($attempt)
            if ($attempt.Attempt -eq 1) { throw (New-SslDownloadFault) }
            $zip = Join-Path $attempt.Outpath 'Xpand.v26.1.601.0.zip'
            Set-Content -Path $zip -Value 'nupkgs'
            $zip
        }
        $result = Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -DelaysSeconds @(0)
        Assert-True (Test-Path $result) 'the artifact from the retried attempt exists'
        Assert-Equal 2 $script:attempts 'the recorded SSL failure was retried'
    }
    finally {
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Case 'T3 a permanent error fails on the first attempt with no retry' {
    $dir = New-CaseDirectory
    try {
        $script:attemptHandler = {
            param($attempt)
            throw [System.ArgumentException]::new('The artifact Xpand is not available for build 36138.')
        }
        $thrown = $null
        try { Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -DelaysSeconds @(0) } catch { $thrown = $_ }
        Assert-True ($null -ne $thrown) 'a permanent error propagates'
        Assert-Equal 1 $script:attempts 'a permanent error is not retried'

        $script:attempts = 0
        $script:attemptHandler = {
            param($attempt)
            throw [System.Net.Http.HttpRequestException]::new('Response status code does not indicate success: 404 (Not Found).', [System.Exception]::new('not found'), [System.Net.HttpStatusCode]::NotFound)
        }
        $thrown = $null
        try { Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -DelaysSeconds @(0) } catch { $thrown = $_ }
        Assert-True ($null -ne $thrown) 'a 404 propagates'
        Assert-Equal 1 $script:attempts 'a 404 fails fast instead of burning the retry budget'
    }
    finally {
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Case 'T4 the archive left by a failed attempt is gone before the next attempt runs' {
    $dir = New-CaseDirectory
    try {
        $script:attemptHandler = {
            param($attempt)
            if ($attempt.Attempt -eq 1) {
                Set-Content -Path (Join-Path $attempt.Outpath 'truncated.zip') -Value 'half'
                New-ConnectionFault
            }
            $script:zipsSeenOnRetry = @(Get-ChildItem -Path $attempt.Outpath -Filter *.zip -File).Count
            $zip = Join-Path $attempt.Outpath 'artifact.zip'
            Set-Content -Path $zip -Value 'nupkgs'
            $zip
        }
        $result = Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -DelaysSeconds @(0)
        Assert-Equal 0 $script:zipsSeenOnRetry 'the truncated archive is removed before the retry'
        Assert-True (Test-Path $result) 'the clean archive from the retry exists'
    }
    finally {
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Case 'T5 attempts stop at the limit and the original error text surfaces' {
    $dir = New-CaseDirectory
    try {
        $script:attemptHandler = {
            param($attempt)
            throw (New-SslDownloadFault)
        }
        $thrown = $null
        try { Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -MaxAttempts 3 -DelaysSeconds @(0) } catch { $thrown = $_ }
        Assert-True ($null -ne $thrown) 'exhausting the attempts propagates the failure'
        Assert-Equal 3 $script:attempts 'the attempt count stops at -MaxAttempts'
        Assert-True ($thrown.Exception.Message -match 'SSL connection could not be established') 'the original error text survives the retries'
    }
    finally {
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Case 'T6 a first-attempt success returns with exactly one attempt' {
    $dir = New-CaseDirectory
    try {
        $script:attemptHandler = {
            param($attempt)
            $zip = Join-Path $attempt.Outpath 'artifact.zip'
            Set-Content -Path $zip -Value 'nupkgs'
            $zip
        }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -DelaysSeconds @(60)
        $watch.Stop()
        Assert-Equal 1 $script:attempts 'a success on the first attempt is not repeated'
        Assert-True ($watch.Elapsed.TotalSeconds -lt 5) 'a success never waits for the backoff'
        Assert-True (Test-Path $result) 'the artifact path is returned'
    }
    finally {
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Case 'T7 the wrapper forwards its arguments and invents no others' {
    $dir = New-CaseDirectory
    try {
        $script:attemptHandler = {
            param($attempt)
            Join-Path $attempt.Outpath 'artifact.zip'
        }
        Get-AzArtifactWithRetry -BuildId 36138 -Outpath $dir -ArtifactName 'Xpand' -NoExpandArchive -DelaysSeconds @(0) | Out-Null
        Assert-Equal 36138 $script:lastArguments.BuildId 'the build id reaches Get-AzArtifact'
        Assert-Equal $dir $script:lastArguments.Outpath 'the out path reaches Get-AzArtifact'
        Assert-Equal 'Xpand' $script:lastArguments.ArtifactName 'the artifact name reaches Get-AzArtifact'
        Assert-True ($script:lastArguments.NoExpandArchive) 'the NoExpandArchive switch reaches Get-AzArtifact'
    }
    finally {
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host ("{0} passed, {1} failed" -f $script:passed, $script:failed)
exit $script:failed
