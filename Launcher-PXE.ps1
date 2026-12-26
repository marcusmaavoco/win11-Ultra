# Paste into Schneegans as the LAST "first logon" custom script (PowerShell).
# Downloads Ultra.zip from the iVentoy server, unpacks it to C:, starts Ultra.ps1 hidden.
$pxeServer = '$$VT_SERVER_IP$$'   # iVentoy fills these in at boot
$pxePort = '$$VT_HTTP_PORT$$'
$pxeHash = ''   # optional SHA256 of Ultra.zip
$dest = 'C:\Windows\Setup\Scripts\Ultra'
$log = 'C:\Windows\Setup\Scripts\Ultra-launcher.log'
function Note($t) { Add-Content -LiteralPath $log -Value ('{0:u} {1}' -f (Get-Date), $t) }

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
New-Item -ItemType Directory -Path $dest -Force | Out-Null
Copy-Item -Path (Join-Path $hit.Path '*') -Destination $dest -Recurse -Force
Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dest\Ultra.ps1`""
