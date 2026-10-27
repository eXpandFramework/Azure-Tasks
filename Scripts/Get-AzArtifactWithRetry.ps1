# Retry wrapper around Get-AzArtifact.
#
# Why: Publish-Nuget-Packages.ps1 runs with $ErrorActionPreference="stop", and Get-AzArtifact
# downloads with a bare WebClient.DownloadFile that has no retry. A single TLS handshake fault
# on the hosted agent therefore ends the whole publish (build 36140, 26.1.601.0:
# 'The SSL connection could not be established, see inner exception.').
#
# Only faults another attempt can cure are retried. A 4xx stays permanent, so a missing
# artifact fails fast instead of burning the retry budget.

function Test-TransientDownloadError {
    <#
        .SYNOPSIS
        Says whether a failed artifact fetch is worth another attempt.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $chain = @()
    $exception = $ErrorRecord.Exception
    while ($exception) {
        $chain += $exception
        $exception = $exception.InnerException
    }

    foreach ($item in $chain) {
        $statusCode = 0
        if ($item -is [System.Net.WebException] -and $item.Response -is [System.Net.HttpWebResponse]) {
            $statusCode = [int]$item.Response.StatusCode
        }
        elseif ($item -is [System.Net.Http.HttpRequestException] -and $item.StatusCode) {
            $statusCode = [int]$item.StatusCode
        }
        if ($statusCode -ge 400 -and $statusCode -lt 500 -and $statusCode -ne 408 -and $statusCode -ne 429) {
            return $false
        }
    }

    foreach ($item in $chain) {
        if ($item -is [System.Net.WebException] -or
            $item -is [System.Net.Http.HttpRequestException] -or
            $item -is [System.Net.Sockets.SocketException] -or
            $item -is [System.IO.IOException]) {
            return $true
        }
    }

    foreach ($item in $chain) {
        if ($item.Message -match 'SSL|TLS|connection|timed out|timeout|temporarily|502|503|504|429') {
            return $true
        }
    }

    return $false
}

function Get-AzArtifactWithRetry {
    <#
        .SYNOPSIS
        Get-AzArtifact, retried across transient download faults.

        .DESCRIPTION
        Owns the *.zip archives in -Outpath: an archive left behind by a failed attempt is
        deleted before the next one, so Expand-Archive never sees a truncated file. The last
        exception is rethrown unchanged, so the job log keeps the original error text.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$BuildId,

        [Parameter(Mandatory)]
        [string]$Outpath,

        [string]$ArtifactName,

        [switch]$NoExpandArchive,

        [ValidateRange(1, 20)]
        [int]$MaxAttempts = 5,

        [int[]]$DelaysSeconds = @(5, 15, 30, 60)
    )

    $artifactArguments = @{
        BuildId = $BuildId
        Outpath = $Outpath
    }
    if ($ArtifactName) {
        $artifactArguments.ArtifactName = $ArtifactName
    }
    if ($NoExpandArchive) {
        $artifactArguments.NoExpandArchive = $true
    }

    $delays = @($DelaysSeconds)

    for ($attempt = 1; ; $attempt++) {
        try {
            return Get-AzArtifact @artifactArguments
        }
        catch {
            $failure = $_
            if ($attempt -ge $MaxAttempts -or -not (Test-TransientDownloadError -ErrorRecord $failure)) {
                throw
            }
            $delay = 0
            if ($delays.Count -gt 0) {
                $delay = $delays[[Math]::Min($attempt - 1, $delays.Count - 1)]
            }
            Write-Host ("Artifact download attempt {0} of {1} failed: {2} -- retrying in {3}s" -f $attempt, $MaxAttempts, $failure.Exception.Message, $delay)
            Get-ChildItem -Path $Outpath -Filter *.zip -File -ErrorAction SilentlyContinue |
                Remove-Item -Force -ErrorAction SilentlyContinue
            if ($delay -gt 0) {
                Start-Sleep -Seconds $delay
            }
        }
    }
}
