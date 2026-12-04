#requires -Version 7.0
param(
    [Parameter(Mandatory)][string]$Tool,
    [ValidateSet('24.04', '26.04')][string]$Ubuntu = '26.04'
)

$ErrorActionPreference = 'Stop'
$toolPath = (Resolve-Path -LiteralPath $Tool).Path
$repo = Split-Path $PSScriptRoot
$context = [IO.Directory]::CreateTempSubdirectory('dotcheck-restricted-').FullName
$image = 'dotcheck-restricted:' + [guid]::NewGuid().ToString('N')
$built = $false
try {
    foreach ($file in @('Dockerfile', 'check.sh', 'deny.c')) {
        Copy-Item -LiteralPath "$repo/tests/linux-restricted/$file" -Destination $context
    }
    Copy-Item -LiteralPath $toolPath -Destination "$context/dotcheck"
    Copy-Item -LiteralPath "$repo/tests/fixtures/passed.trx" -Destination $context
    & docker build --platform linux/amd64 --build-arg "UBUNTU=$Ubuntu" --tag $image $context
    if ($LASTEXITCODE) { throw 'Restricted Docker test image build failed' }
    $built = $true
    & docker run --rm --init --platform linux/amd64 --network=none --read-only --user=12345:12345 --cap-drop=ALL `
        --security-opt=no-new-privileges:true --tmpfs '/tmp:rw,exec,nosuid,nodev,mode=1777' --ulimit core=0 `
        $image timeout 90 bash /gate/check.sh
    if ($LASTEXITCODE) { throw "Restricted Docker regression gate failed (exit $LASTEXITCODE)" }
} finally {
    if ($built) { & docker image rm $image | Out-Null }
    Remove-Item -LiteralPath $context -Recurse -Force
}
