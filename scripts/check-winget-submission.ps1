#requires -Version 7.0
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = 'Stop'

if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid release version' }
$items = gh api 'repos/microsoft/winget-pkgs/contents/manifests/f/flyflippy/dotcheck?ref=master'
if ($LASTEXITCODE) { throw 'Could not read the upstream package directory' }
$versions = @($items | ConvertFrom-Json | Where-Object { $_.type -eq 'dir' })
if ($versions.Count -eq 0 -or ($versions | Where-Object { $_.name -notmatch '^\d+\.\d+\.\d+$' })) { throw 'Unexpected catalog version directory' }
if ($versions | Where-Object { [version]$_.name -ge [version]$version }) {
  Write-Output 'submit=false'
  "No submission needed: $version or a newer version is already in winget-pkgs." | Write-Host
  return
}
$search = gh api --method GET search/issues -f 'q=repo:microsoft/winget-pkgs is:pr is:open "flyflippy.dotcheck"' -f per_page=100
if ($LASTEXITCODE) { throw 'Could not search open WinGet pull requests' }
$result = $search | ConvertFrom-Json
if ($result.incomplete_results -or $result.total_count -gt 100) { throw 'Incomplete pull request search; inspect before retrying' }
# The issues endpoint lists the account's own open PRs without relying on search indexing.
$own = gh api --paginate --slurp 'repos/microsoft/winget-pkgs/issues?creator=flyflippy-prog&state=open&per_page=100'
if ($LASTEXITCODE) { throw 'Could not list open submissions by the publishing account' }
$ownPulls = foreach ($page in ($own | ConvertFrom-Json -NoEnumerate)) {
    $page | Where-Object pull_request
}
foreach ($pr in (@($result.items) + @($ownPulls) | Where-Object { $_ } | Sort-Object number -Unique)) {
  $files = gh api --paginate --slurp "repos/microsoft/winget-pkgs/pulls/$($pr.number)/files?per_page=100"
  if ($LASTEXITCODE) { throw 'Could not inspect an open submission' }
  $allFiles = @(foreach ($page in ($files | ConvertFrom-Json -NoEnumerate)) { $page })
    $paths = @($allFiles | Where-Object { $_.filename -like 'manifests/f/flyflippy/dotcheck/*' })
  if ($paths.Count -eq 0) { continue }
  $expected = @('flyflippy.dotcheck.yaml', 'flyflippy.dotcheck.installer.yaml', 'flyflippy.dotcheck.locale.en-US.yaml') |
        ForEach-Object { "manifests/f/flyflippy/dotcheck/$version/$_" }
    if ($allFiles.Count -eq 3 -and $paths.Count -eq 3 -and
        -not ($paths | Where-Object status -ne 'added') -and
        -not (Compare-Object $expected $paths.filename -CaseSensitive)) {
    Write-Output 'submit=false'
    "A submission for $version already exists: $($pr.html_url)" | Write-Host
    return
  }
  throw "Another update is open: $($pr.html_url). Retry after it is resolved."
}
Write-Output 'submit=true'
