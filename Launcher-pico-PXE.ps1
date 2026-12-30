# Paste into Schneegans as the LAST "first logon" custom script (PowerShell). Ultra-pico over iVentoy.
# Runs Pico.ps1 behind a black screen. Pico.zip is normally fetched during Windows setup already.
$pxeServer = '$$VT_SERVER_IP$$'   # iVentoy fills these in at boot
$pxePort = '$$VT_HTTP_PORT$$'
$work = "$env:SystemDrive\tmp\UltraPico"
$pico = "$work\media\Ultra-pico\Pico.ps1"
New-Item -ItemType Directory -Path $work -Force | Out-Null
# Pico runs as administrator from here, so only administrators may change it
& icacls.exe $work /inheritance:r /grant '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
function Note($t) { Add-Content -LiteralPath "$work\pico.log" -Value ('{0:u} {1}' -f (Get-Date), $t) -Encoding UTF8 }
$ProgressPreference = 'SilentlyContinue'
$base = "http://${pxeServer}:$pxePort/user/ultra"

# black screen until the setup window is up
try {
    Invoke-WebRequest -Uri "$base/Cover.ps1" -OutFile "$work\Cover.ps1" -UseBasicParsing -TimeoutSec 30
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$work\Cover.ps1`" -Heartbeat `"$work\alive`""
} catch { Note "No black screen: $($_.Exception.Message)" }

for ($i = 0; $i -lt 12 -and -not (Test-Path -LiteralPath $pico); $i++) {
    try {
        $zip = Join-Path $env:TEMP 'Pico.zip'
        Invoke-WebRequest -Uri "$base/Pico.zip" -OutFile $zip -UseBasicParsing -TimeoutSec 600
        Expand-Archive -LiteralPath $zip -DestinationPath "$work\media" -Force
    } catch { Note "Download from $base/Pico.zip failed: $($_.Exception.Message)"; Start-Sleep -Seconds 5 }
}
if (-not (Test-Path -LiteralPath $pico)) {
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show('Ultra-pico could not be downloaded from the iVentoy server. Debloat did not run.', 'Setup')
    return
}
Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$pico`""
