# A fresh Windows often has winget not ready yet. Make it work before the apps are installed.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function Test-Winget {
    try {
        $exe = (Get-Command winget.exe -ErrorAction SilentlyContinue).Source
        if (-not $exe) { $exe = "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe" }
        $version = & $exe --version
        if ($LASTEXITCODE -eq 0) { $script:winget = $exe; return $version }
    } catch { }
}

$version = Test-Winget
if (-not $version) {
    'Registering the built-in App Installer...'
    try { Add-AppxPackage -RegisterByFamilyName -MainPackage 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe' } catch { $_.Exception.Message }
    Start-Sleep -Seconds 10
    $version = Test-Winget
}
if (-not $version) {
    'Downloading winget from GitHub (microsoft/winget-cli)...'
    $work = Join-Path $env:TEMP 'ultra-winget'
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $release = Invoke-RestMethod 'https://api.github.com/repos/microsoft/winget-cli/releases/latest' `
        -Headers @{ 'User-Agent' = 'Ultra-Setup' } -TimeoutSec 60
    foreach ($n in 'DesktopAppInstaller_Dependencies.zip', 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle') {
        $asset = $release.assets | Where-Object name -eq $n
        Invoke-WebRequest $asset.browser_download_url -OutFile "$work\$n" -UseBasicParsing -TimeoutSec 900
    }
    Expand-Archive "$work\DesktopAppInstaller_Dependencies.zip" "$work\deps" -Force
    $deps = @(Get-ChildItem "$work\deps\x64" -Filter *.appx | ForEach-Object FullName)
    Add-AppxPackage -Path "$work\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle" -DependencyPath $deps
    Start-Sleep -Seconds 10
    $version = Test-Winget
}
if (-not $version) { 'winget could not be set up; apps will use GitHub or your own files'; exit 1 }
# winget's default downloader (Delivery Optimization) can crawl for minutes: use plain Windows downloads
$settings = "$env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\settings.json"
try {
    New-Item -ItemType Directory -Path (Split-Path $settings) -Force | Out-Null
    if (Test-Path -LiteralPath $settings) { Copy-Item -LiteralPath $settings -Destination "$settings.before-ultra" -Force }
    Set-Content -LiteralPath $settings -Value '{ "network": { "downloader": "wininet" }, "telemetry": { "disable": true } }' -Encoding ASCII
} catch { "Could not set the winget downloader: $($_.Exception.Message)" }
'Updating the winget package list (once, for all apps)...'
& $winget source update --disable-interactivity | Out-Null
# the list is fresh now: stop winget from checking it again before every app
if ($LASTEXITCODE -eq 0) {
    try { Set-Content -LiteralPath $settings -Value '{ "network": { "downloader": "wininet" }, "telemetry": { "disable": true }, "source": { "autoUpdateIntervalInMinutes": 0 } }' -Encoding ASCII } catch { }
}
"winget $version is ready"
exit 0
