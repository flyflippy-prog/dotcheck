#requires -Version 7.0
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Tag)

$ErrorActionPreference = 'Stop'
if ($Tag -cnotmatch '^v\d+\.\d+\.\d+$') { throw 'Expected a stable release tag' }
if (-not $env:GH_TOKEN -or $env:GITHUB_REPOSITORY -notmatch '^[\w.-]+/[\w.-]+$') {
    throw 'GitHub repository and read-only workflow token are required'
}
# Only a real HTTP 404 means the release does not exist. Do not treat
# authentication failures, throttling or service errors as a missing release.
$response = Invoke-RestMethod -Uri "https://api.github.com/repos/$env:GITHUB_REPOSITORY/releases/tags/$Tag" -Headers @{ Authorization = "Bearer $env:GH_TOKEN"; Accept = 'application/vnd.github+json' } -SkipHttpErrorCheck -StatusCodeVariable status -TimeoutSec 30
if ($status -eq 404) { return }
if ($status -ne 200) { throw "Could not check release state (HTTP $status)" }
if ($response.tag_name -cne $Tag -or $response.draft -ne $true -or
    $response.prerelease -ne $false -or @($response.assets).Count -ne 0) {
    throw 'An existing published release or populated/non-stable draft must not be rebuilt or attested'
}
