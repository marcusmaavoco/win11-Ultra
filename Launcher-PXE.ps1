# Paste into Schneegans as the LAST "first logon" custom script (PowerShell).
# Downloads Ultra.zip from the iVentoy server, unpacks it to C:, starts Ultra.ps1 hidden.
$pxeServer = '$$VT_SERVER_IP$$'   # iVentoy fills these in at boot
$pxePort = '$$VT_HTTP_PORT$$'
$pxeHash = ''   # optional SHA256 of Ultra.zip
$dest = "$env:SystemDrive\tmp\Ultra"
New-Item -ItemType Directory -Path $dest -Force | Out-Null
# Ultra runs as administrator from here, so only administrators may change it
& icacls.exe $dest /inheritance:r /grant '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
New-Item -ItemType Directory -Path "$dest\logs" -Force | Out-Null
$log = "$dest\logs\Ultra.log"      # the one log of the whole setup
# this is the last first sign-in script: Ultra reads the marker to know they all ran
Set-Content -LiteralPath "$dest\firstlogon-done" -Value ''
function Note($t) { Add-Content -LiteralPath $log -Value ('{0:u} {1}' -f (Get-Date), $t) -Encoding UTF8 }

# normally already downloaded and started during Windows setup (SystemSettings.ps1); this is the fallback
if ((Test-Path "$dest\Ultra.ps1") -and (Get-ScheduledTask -TaskName 'UltraResume' -ErrorAction SilentlyContinue)) { return }

# black screen while Ultra.zip is downloaded and unpacked: the cover script is small and comes first
function Start-CoverFromServer {
    if (-not $pxeServer -or $pxeServer.StartsWith('$')) { return }
    try {
        $cover = Join-Path $dest 'Cover.ps1'
        Invoke-WebRequest -Uri "http://${pxeServer}:$pxePort/user/ultra/Ultra/Cover.ps1" -OutFile $cover -UseBasicParsing -TimeoutSec 30
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$cover`" -Heartbeat `"$dest\alive`""
    } catch { Note "No black screen: $($_.Exception.Message)" }
}

function Get-UltraFromServer {
    # iVentoy replaces the placeholders at boot; if it did not, there is no address to use
    if (-not $pxeServer -or $pxeServer.StartsWith('$')) { Note 'No server address was filled in'; return }
    $url = "http://${pxeServer}:$pxePort/user/ultra/Ultra.zip"
    $work = Join-Path $env:TEMP 'ultra-download'
    try {
        New-Item -ItemType Directory -Path $work -Force | Out-Null
        $zip = Join-Path $work 'Ultra.zip'
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing -TimeoutSec 600
        if ($pxeHash -and (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $pxeHash) {
            Note 'Downloaded Ultra.zip does not match the expected hash, not used'
            return
        }
        Expand-Archive -LiteralPath $zip -DestinationPath "$work\files" -Force
        if (Test-Path -LiteralPath "$work\files\Ultra\Ultra.ps1") { [pscustomobject]@{ Path = "$work\files\Ultra" } }
    } catch { Note "Download from $url failed: $($_.Exception.Message)" }
}

Start-CoverFromServer
$hit = $null
for ($i = 0; $i -lt 12 -and -not $hit; $i++) {
    $hit = Get-UltraFromServer
    if (-not $hit) { Start-Sleep -Seconds 5 }
}
if (-not $hit) {
    Note 'Ultra.zip could not be downloaded'
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show('Ultra could not be downloaded from the iVentoy server. Debloat and apps did not run.', 'Setup')
    return
}
Note "Using $($hit.Path)"
Copy-Item -Path (Join-Path $hit.Path '*') -Destination $dest -Recurse -Force
# on disk before anything else happens: a forced power-off must not leave half-written scripts
try { Write-VolumeCache -DriveLetter $env:SystemDrive.Substring(0, 1) } catch { Note "Could not flush to disk: $($_.Exception.Message)" }
Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dest\Ultra.ps1`""
