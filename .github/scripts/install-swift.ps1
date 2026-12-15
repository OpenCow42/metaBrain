$ErrorActionPreference = 'Stop'
$installer = Join-Path $env:RUNNER_TEMP swift-installer.exe
$url = 'https://download.swift.org/swift-6.3.2-release/windows10/swift-6.3.2-RELEASE/swift-6.3.2-RELEASE-windows10.exe'
curl.exe -fsSL --retry 3 $url -o $installer
if ($LASTEXITCODE -ne 0 -or (Get-FileHash $installer -Algorithm SHA256).Hash -ne 'F5158308A937C0E9CBAA538993F7C2E46BD77CE56F271659F7A0629E6037092E') {throw 'Installer digest mismatch'}
$proc = Start-Process $installer -Wait -PassThru -ArgumentList '/quiet','/norestart'
if ($proc.ExitCode -notin 0,3010) {throw "Swift installer exited $($proc.ExitCode)"}
foreach ($scope in 'Machine','User') {
    $values = [Environment]::GetEnvironmentVariables($scope)
    foreach ($key in $values.Keys) {
        if ($key -eq 'Path') {$env:Path += ';' + [Environment]::ExpandEnvironmentVariables($values[$key])}
        elseif ($key -match '^(SWIFT|SDKROOT|DEVELOPER_DIR)') {[Environment]::SetEnvironmentVariable($key,$values[$key],'Process')}
    }
}
swift --version
if ($LASTEXITCODE -ne 0) {throw 'Swift installation failed'}
