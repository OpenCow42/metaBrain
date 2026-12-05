$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Remove-Item Env:METABRAIN_VERSION -ErrorAction SilentlyContinue
if (Get-Command swift,swiftc -ErrorAction SilentlyContinue) { throw 'Swift is present on the validation VM' }
$zip = Join-Path $env:GITHUB_WORKSPACE 'validated/metabrain-1.5.0-windows-x86_64.zip'
$digest = ((Get-Content "$zip.sha256" -Raw).Trim() -split '\s+')[0]
if ((Get-FileHash -Algorithm SHA256 $zip).Hash -ne $digest) { throw 'Windows clean VM checksum failed' }
$work = Join-Path $env:TEMP ("metabrain-1.5.0-clean-" + [guid]::NewGuid().ToString('N').Substring(0,8))
Expand-Archive -LiteralPath $zip -DestinationPath $work
$client = Join-Path $work mb.exe
$daemon = Join-Path $work mbd.exe
if (!(Test-Path (Join-Path $work swiftCore.dll))) { throw 'swiftCore.dll is missing from the archive' }
$v = & $client version --no-server --no-release-check
if ($LASTEXITCODE -ne 0 -or ($v | ConvertFrom-Json).currentTag -ne '1.5.0') { throw 'mb version failed' }
$v = & $daemon version
if ($LASTEXITCODE -ne 0 -or ($v | ConvertFrom-Json).currentTag -ne '1.5.0') { throw 'mbd version failed' }

$store = Join-Path $work store.leveldb
& $client init --no-server --store $store | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Windows direct init failed' }
& $client put --no-server --store $store /direct 'portable Windows smoke test' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Windows direct put failed' }
$note = & $client get --no-server --store $store /direct
if ($LASTEXITCODE -ne 0 -or ($note | ConvertFrom-Json).body -ne 'portable Windows smoke test') { throw 'Windows direct get failed' }
$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$probe.Start()
$port = $probe.LocalEndpoint.Port
$probe.Stop()
$endpoint = "http://127.0.0.1:$port"
$process = Start-Process -FilePath $daemon -ArgumentList @('serve','--host','127.0.0.1','--port',"$port",'--store',('"' + $store + '"')) -PassThru -RedirectStandardError (Join-Path $work daemon.err)
try {
    $healthy = $false
    for ($i = 0; $i -lt 20 -and !$healthy; $i++) {
        if ($process.HasExited) { throw "Windows daemon exited: $(Get-Content (Join-Path $work daemon.err) -Raw)" }
        try { $healthy = (Invoke-WebRequest -Uri "$endpoint/health" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { Start-Sleep -Milliseconds 500 }
    }
    if (!$healthy) { throw 'Windows daemon health check failed' }
    $note = & $client get --server $endpoint --store $store /direct
    if ($LASTEXITCODE -ne 0 -or ($note | ConvertFrom-Json).body -ne 'portable Windows smoke test') { throw 'Windows daemon get failed' }
    & $client put --server $endpoint --store $store /references.md '[Private](http://127.0.0.1/test)' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Windows reference setup failed' }
    $audit = & $client lint --server $endpoint --store $store /references.md --references --format json
    if ($LASTEXITCODE -ne 0 -or ($audit | ConvertFrom-Json).referenceChecks[0].kind -ne 'externalURL') { throw 'Windows reference audit failed' }
    if (!(Get-Command curl.exe -ErrorAction SilentlyContinue)) { throw 'curl is unavailable on the validation VM' }
    & {
        $audit = & $client lint --server $endpoint --store $store /references.md --check-external --format json
        if ($LASTEXITCODE -ne 0 -or ($audit | ConvertFrom-Json).externalChecks[0].status -ne 'blocked') { throw 'Windows external probe failed to reject a loopback URL' }
        & $client put --server $endpoint --store $store /public.md '[RFC 9110](https://www.rfc-editor.org/rfc/rfc9110.html)' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Windows public reference setup failed' }
        $env:HTTPS_PROXY = 'http://127.0.0.1:1'
        $audit = & $client lint --server $endpoint --store $store /public.md --check-external --format json
        if ($LASTEXITCODE -ne 0 -or ($audit | ConvertFrom-Json).externalChecks[0].status -ne 'reachable') { throw "Windows public URL probe failed: $audit" }
        Write-Output "VERIFIED_WINDOWS_PUBLIC_HTTPS=200"

    }
    & $client put --server $endpoint --store $store /daemon 'portable daemon write' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Windows daemon put failed' }
} finally {
    if (!$process.HasExited) { Stop-Process -Id $process.Id }
}
Write-Output "VERIFIED_CLEAN_WINDOWS_SHA256=$digest"
