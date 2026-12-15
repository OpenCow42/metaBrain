$commit = '2f49de8c4ed0c8703752938578ac55b88649ee7b'
$ErrorActionPreference = 'Stop'
Remove-Item Env:METABRAIN_VERSION -ErrorAction SilentlyContinue
$env:GIT_TERMINAL_PROMPT = '0'
$env:GIT_CONFIG_COUNT = '1'
$env:GIT_CONFIG_KEY_0 = 'url.https://github.com/.insteadOf'
$env:GIT_CONFIG_VALUE_0 = 'git@github.com:'
$work = Join-Path $env:USERPROFILE ("metabrain-1.10.0-" + $commit.Substring(0,12) + "-" + [guid]::NewGuid().ToString('N').Substring(0,8))
Write-Output "BUILD_DIR=$work"
git clone --quiet --no-checkout https://github.com/OpenCow42/metaBrain.git $work
if ($LASTEXITCODE -ne 0) { throw 'git clone failed' }
Set-Location $work
git checkout --quiet --detach $commit
if ($LASTEXITCODE -ne 0 -or (git rev-parse HEAD) -ne $commit) { throw 'wrong source commit' }
swift --version
if ($LASTEXITCODE -ne 0) { throw 'Swift unavailable' }
& .\Scripts\windows\package.ps1 -Version 1.10.0 | ConvertTo-Json -Depth 4
$dist = Join-Path $work dist
$zip = Join-Path $dist metabrain-1.10.0-windows-x86_64.zip
$digest = ((Get-Content "$zip.sha256" -Raw).Trim() -split '\s+')[0]
if ((Get-FileHash -Algorithm SHA256 $zip).Hash -ne $digest) { throw 'checksum failed' }
$stage = Join-Path $dist metabrain-1.10.0-windows-x86_64
$clientVersion = & (Join-Path $stage mb.exe) version --no-server --no-release-check
if ($LASTEXITCODE -ne 0 -or ($clientVersion | ConvertFrom-Json).currentTag -ne '1.10.0') { throw 'mb version check failed' }
$daemonVersion = & (Join-Path $stage mbd.exe) version
if ($LASTEXITCODE -ne 0 -or ($daemonVersion | ConvertFrom-Json).currentTag -ne '1.10.0') { throw 'mbd version check failed' }
Write-Output "ARCHIVE=$zip"
Write-Output "VERIFIED_BUILDER=$commit"

$validated = Join-Path $env:GITHUB_WORKSPACE validated
New-Item $validated -ItemType Directory -Force | Out-Null
Copy-Item $zip,"$zip.sha256" $validated
