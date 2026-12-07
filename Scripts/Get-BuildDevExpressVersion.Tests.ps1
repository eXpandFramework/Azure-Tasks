#!/usr/bin/env pwsh
# Behavior contract for the release page's "compiled against" line.
# Run: pwsh -NoProfile -File Scripts\Get-BuildDevExpressVersion.Tests.ps1
#
# Only the outside world is stubbed: the feed that used to answer the version, the GitHub commit
# lookup, and the console writer. The helper, the sentence the notes script composes around the
# version, and the product name it puts in front of it are shipped code.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. "$PSScriptRoot\Get-BuildDevExpressVersion.ps1"

$script:passed = 0
$script:failed = 0
$script:feedCalls = 0
$script:feedAnswer = '26.1.3'

function Get-DevExpressVersion {
    param([string]$Version)
    $script:feedCalls++
    $script:feedAnswer
}

function Get-VersionPart {
    param($Version, [string]$Part)
    $parsed = [version]"$Version"
    $pieces = @($parsed.Major, $parsed.Minor)
    if ($parsed.Build -ge 0) {
        $pieces += $parsed.Build
    }
    ($pieces -join '.')
}

function Get-GitHubCommitIssue {
    param($Repository1, $Repository2, $Token, $Organization, $Since, $Branch)
    [PSCustomObject]@{
        GitHubCommit = [PSCustomObject]@{ Commit = [PSCustomObject]@{ Message = 'stubbed commit'; Author = @() } }
        Issues       = @([PSCustomObject]@{ User = [PSCustomObject]@{ Login = 'stubbeduser'; HtmlUrl = 'https://github.com/stubbeduser' } })
    }
}

function New-GithubReleaseNotes {
    param($CommitIssues)
    ''
}

function Get-GitHubIssueComment {
    param($Repository, $Token, $Organization)
    @()
}

function Write-HostFormatted {
    param($Message, [switch]$Section)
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
    $script:feedCalls = 0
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

function New-Notes {
    param([string]$DevExpressVersion, [string]$ProductName)
    $arguments = @{
        Date        = [System.DateTimeOffset]::Parse('2026-12-07T00:00:00Z')
        Repository1 = 'eXpand'
        Repository2 = 'Reactive.XAF'
        GitHubToken = 'not-used'
        Version     = '4.261.6.2'
        Branch      = 'lab'
    }
    if ($DevExpressVersion) {
        $arguments.DevExpressVersion = $DevExpressVersion
    }
    if ($ProductName) {
        $arguments.ProductName = $ProductName
    }
    $userNotes = ''
    $notes = $null
    . "$PSScriptRoot\GitHub-ReleaseNotes.ps1" @arguments
    $notes
}

function Get-SentenceLine {
    param([string]$Notes)
    ($Notes -split "`n" | Where-Object { $_ -match 'compiled against' } | Select-Object -First 1)
}

Invoke-Case 'T1 a four-part build number yields the version after the dash' {
    Assert-Equal '26.1.7' (Get-BuildDevExpressVersion '4.261.6.2-26.1.7.0') 'the build number 4.261.6.2-26.1.7.0 carries 26.1.7'
}

Invoke-Case 'T2 a three-part version after the dash is kept as it is' {
    Assert-Equal '26.1.3' (Get-BuildDevExpressVersion '4.261.6.0-26.1.3') 'the build number 4.261.6.0-26.1.3 carries 26.1.3'
}

Invoke-Case 'T3 a build number with no version after the dash throws' {
    $noDash = $null
    try { Get-BuildDevExpressVersion '20261206.1' } catch { $noDash = $_ }
    Assert-True ($null -ne $noDash) 'a build number with no dash is refused'
    Assert-True ($noDash.Exception.Message.Contains('20261206.1')) 'the refusal names the build number'

    $emptyPart = $null
    try { Get-BuildDevExpressVersion '4.261.6.2-' } catch { $emptyPart = $_ }
    Assert-True ($null -ne $emptyPart) 'a build number whose dash carries nothing is refused'
    Assert-True ($emptyPart.Exception.Message.Contains('4.261.6.2-')) 'the refusal names the build number'
}

Invoke-Case 'T4 the notes script uses the version it is handed and never asks the feed' {
    $notes = New-Notes -DevExpressVersion '26.1.7' -ProductName 'DevExpress'
    Assert-Equal 0 $script:feedCalls 'a handed-in version means the feed is never asked'
    $sentence = Get-SentenceLine $notes
    Assert-True ($sentence.Contains('v26.1.7')) "the handed-in version reaches the sentence, got [$sentence]"
}

Invoke-Case 'T5 the notes script asks the feed when nothing is handed in' {
    $notes = New-Notes
    Assert-Equal 1 $script:feedCalls 'with no version handed in the feed is asked exactly once'
    $sentence = Get-SentenceLine $notes
    Assert-True ($sentence.Contains('v26.1.3')) "the feed answer reaches the sentence, got [$sentence]"
}

Invoke-Case 'T6 the product named in the sentence follows the label handed in' {
    $default = Get-SentenceLine (New-Notes -DevExpressVersion '26.1.7')
    Assert-True ($default.Contains('compiled against Reactive.XAF v26.1.7')) "with no label the product stays Reactive.XAF, got [$default]"

    $labelled = Get-SentenceLine (New-Notes -DevExpressVersion '26.1.7' -ProductName 'DevExpress')
    Assert-True ($labelled.Contains('compiled against DevExpress v26.1.7')) "with the label the product reads DevExpress, got [$labelled]"
}

Write-Host ""
Write-Host ("{0} passed, {1} failed" -f $script:passed, $script:failed)
exit $script:failed
