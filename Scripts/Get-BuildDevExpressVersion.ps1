# The DevExpress version a pipeline build ran with is part of its own build number:
# <package version>-<DevExpress version>, e.g. 4.261.6.2-26.1.7.0. This returns that second
# half so a release page states the version the build used instead of asking a feed for one.
function Get-BuildDevExpressVersion {
    param(
        [Parameter(Mandatory)]
        [string]$BuildNumber
    )
    $dashIndex = $BuildNumber.IndexOf('-')
    if ($dashIndex -lt 0) {
        throw "Build number '$BuildNumber' carries no DevExpress version: expected <package version>-<DevExpress version>."
    }

    $part = $BuildNumber.Substring($dashIndex + 1).Trim()
    if (-not $part) {
        throw "Build number '$BuildNumber' carries nothing after its dash: expected <package version>-<DevExpress version>."
    }

    $parsed = $null
    if (-not [version]::TryParse($part, [ref]$parsed)) {
        throw "Build number '$BuildNumber' carries '$part' after its dash, which is not a version."
    }

    $pieces = @($parsed.Major, $parsed.Minor)
    if ($parsed.Build -ge 0) {
        $pieces += $parsed.Build
    }
    if ($parsed.Revision -gt 0) {
        $pieces += $parsed.Revision
    }
    ($pieces -join '.')
}
