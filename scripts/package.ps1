#requires -Version 7.0
[CmdletBinding()]
param([string]$OutputDirectory, [switch]$ReusePublish)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$project = Join-Path $repo 'src/dotcheck/dotcheck.csproj'
$properties = ([xml](Get-Content -LiteralPath $project -Raw)).Project.PropertyGroup
$version = $properties.Version
$framework = $properties.TargetFramework
$rid = if ($IsLinux) { 'linux-x64' } else { 'win-x64' }
if ((-not $IsLinux -and -not $IsWindows) -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Packaging requires Windows or Linux x64'
}
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'Expected a three-part project version' }
if (-not $OutputDirectory) { $OutputDirectory = "artifacts/dotcheck-$version-$rid" }
$output = [IO.Path]::GetFullPath((Join-Path $repo $OutputDirectory))
$comparison = if ($IsLinux) { [StringComparison]::Ordinal } else { [StringComparison]::OrdinalIgnoreCase }
if (-not $output.StartsWith(([IO.Path]::GetFullPath($repo) + [IO.Path]::DirectorySeparatorChar), $comparison)) {
    throw 'Package output must stay inside workspace'
}
$archive = $output + $(if ($IsLinux) { '.tar.gz' } else { '.zip' })
if ((Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath "$archive.sha256")) { throw 'Existing archive or checksum is preserved' }
if (-not $ReusePublish) {
    if (Test-Path -LiteralPath $output) { throw 'Existing output is preserved; choose a new output directory' }
    & dotnet publish $project -c Release -r $rid --self-contained true -p:PublishAot=false -o $output -v:q -m:1 /nodeReuse:false
    if ($LASTEXITCODE) { throw 'Publish failed' }
}
$exe = Join-Path $output $(if ($IsLinux) { 'dotcheck' } else { 'dotcheck.exe' })
if (-not (Test-Path -LiteralPath $exe)) { throw 'Missing published executable' }
if ($IsLinux) {
    & chmod 755 -- $exe
    if ($LASTEXITCODE) { throw 'Could not set executable permissions' }
    $identity = & $exe --version -Json
    if ($LASTEXITCODE) { throw 'Could not identify the published Linux executable' }
    $identity = $identity | ConvertFrom-Json
    if ($identity.toolVersion -ne $version -or $identity.runtimeId -ne $rid -or $identity.buildMode -ne 'managed') {
        throw 'Executable identity does not match the package'
    }
} elseif ([Diagnostics.FileVersionInfo]::GetVersionInfo($exe).FileVersion -ne "$version.0") { throw 'Executable version does not match the project' }
if (Test-Path -LiteralPath (Join-Path $output 'evidence')) {
    throw 'Output contains local evidence; choose a fresh output directory'
}
$runtimeConfig = Get-Content (Join-Path $repo "src/dotcheck/bin/Release/$framework/$rid/dotcheck.runtimeconfig.json") -Raw | ConvertFrom-Json
$runtimeVersion = ($runtimeConfig.runtimeOptions.includedFrameworks | Where-Object name -eq 'Microsoft.NETCore.App').version
$assets = Get-Content (Join-Path $repo 'src/dotcheck/obj/project.assets.json') -Raw | ConvertFrom-Json -AsHashtable
$packageRoot = $assets.packageFolders.Keys | ForEach-Object {
    Join-Path $_ "microsoft.netcore.app.runtime.$rid/$runtimeVersion"
} | Where-Object {
    (Test-Path -LiteralPath (Join-Path $_ 'LICENSE.TXT')) -and (Test-Path -LiteralPath (Join-Path $_ 'THIRD-PARTY-NOTICES.TXT'))
} | Select-Object -First 1
if (!$packageRoot) { throw "Could not locate licensing files for runtime pack $runtimeVersion in the restored package folders" }
Copy-Item (Join-Path $packageRoot 'LICENSE.TXT') (Join-Path $output 'DOTNET-LICENSE.TXT')
Copy-Item (Join-Path $packageRoot 'THIRD-PARTY-NOTICES.TXT') (Join-Path $output 'DOTNET-THIRD-PARTY-NOTICES.TXT')
foreach ($name in @('LICENSE', 'NOTICE', 'README.md', 'CONTRIBUTING.md', 'CODE_OF_CONDUCT.md', 'SECURITY.md', 'CHANGELOG.md')) {
    Copy-Item -LiteralPath (Join-Path $repo $name) -Destination $output
}
New-Item -ItemType Directory -Force (Join-Path $output 'docs') | Out-Null
foreach ($name in @('architecture.md', 'compatibility.md', 'development.md', 'installation.md', 'licensing.md', 'releasing.md', 'usage.md', 'winget.md')) {
    Copy-Item -LiteralPath (Join-Path $repo "docs/$name") -Destination (Join-Path $output 'docs')
}
$sources = Get-ChildItem (Join-Path $repo 'src/dotcheck') -File | Sort-Object Name | ForEach-Object {
    @{ path = [IO.Path]::GetRelativePath($repo, $_.FullName).Replace('\', '/'); sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash }
}
$gitHead = & git -C $repo rev-parse --verify HEAD 2>$null
if ($LASTEXITCODE -ne 0) { $gitHead = $null }
@{
    version = $version; target = $rid; selfContained = $true; singleFile = $true
    runtimeVersion = $runtimeVersion; sdk = (& dotnet --version).Trim(); utc = [datetime]::UtcNow.ToString('o')
    gitHead = $gitHead; license = 'Apache-2.0'; sources = $sources
    localEvidenceIncluded = $false
    verification = 'Acceptance checks must run against this packaged executable before release'
} | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $output 'build-metadata.json')
Get-ChildItem $output -File -Recurse | Where-Object Name -ne 'SHA256SUMS.txt' | Sort-Object FullName | ForEach-Object {
    (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + [IO.Path]::GetRelativePath($output, $_.FullName).Replace('\', '/')
} | Set-Content (Join-Path $output 'SHA256SUMS.txt')
if ($IsLinux) {
    & tar -czf $archive -C (Split-Path $output) -- (Split-Path $output -Leaf)
    if ($LASTEXITCODE) { throw 'Linux archive creation failed' }
} else {
    Compress-Archive -LiteralPath $output -DestinationPath $archive
}
(Get-FileHash $archive -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + [IO.Path]::GetFileName($archive) | Set-Content ($archive + '.sha256')
"PASS package=$output archive=$archive"
