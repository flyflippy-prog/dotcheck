#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$gate = Join-Path $PSScriptRoot '../scripts/check-winget-submission.ps1'
$package = 'manifests/f/flyflippy/dotcheck'
function gh {
    $global:LASTEXITCODE = 0
    $request = $args -join ' '
    switch -Wildcard ($request) {
        '*contents/manifests*' { return '[{"name":"1.3.2","type":"dir"}]' }
        '*search/issues*' {
            if ($scenario -eq 'search-failure') { $global:LASTEXITCODE = 1; return }
            if ($scenario -eq 'incomplete') { return '{"incomplete_results":true,"total_count":0,"items":[]}' }
            return '{"incomplete_results":false,"total_count":0,"items":[]}'
        }
        '*issues?creator=*' {
            if ($scenario -eq 'clear') { return '[[]]' }
            return '[[{"number":123,"pull_request":{},"html_url":"https://github.com/microsoft/winget-pkgs/pull/123"}]]'
        }
        '*pulls/123/files*' {
            $version = if ($scenario -eq 'competing') { '1.3.3' } else { '1.3.4' }
            $files = @('flyflippy.dotcheck.yaml', 'flyflippy.dotcheck.installer.yaml', 'flyflippy.dotcheck.locale.en-US.yaml') |
                ForEach-Object { @{status='added';filename="$package/$version/$_"} }
            if ($scenario -eq 'extra') { $files += @{status='modified';filename='README.md'} }
            return ConvertTo-Json -InputObject @(, @($files)) -Compress -Depth 4
        }
        default { throw "Unexpected test API request: $request" }
    }
}
foreach ($case in @(
    @{Scenario='published';Version='1.3.2';Expected='submit=false'}
    @{Scenario='older';Version='1.3.1';Expected='submit=false'}
    @{Scenario='clear';Version='1.3.4';Expected='submit=true'}
    @{Scenario='unindexed-own-pr';Version='1.3.4';Expected='submit=false'}
    @{Scenario='competing';Version='1.3.4';Error='Another update is open'}
    @{Scenario='extra';Version='1.3.4';Error='Another update is open'}
    @{Scenario='incomplete';Version='1.3.4';Error='Incomplete pull request search'}
    @{Scenario='search-failure';Version='1.3.4';Error='Could not search open WinGet pull requests'}
)) {
    $scenario = $case.Scenario
    $actual = $null
    $failure = $null
    try { $actual = & $gate -Version $case.Version } catch { $failure = $_.Exception.Message }
    if ($case.Error) {
        if ($failure -notlike "$($case.Error)*") { throw "Expected a blocked case: $scenario (actual: $failure)" }
    } elseif ($failure -or $actual -cne $case.Expected) {
        throw "Unexpected decision for ${scenario}: $actual $failure"
    }
}
'PASS WinGet submission decisions'
