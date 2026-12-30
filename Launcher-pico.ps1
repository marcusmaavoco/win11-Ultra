# Paste into Schneegans as the LAST "first logon" custom script (PowerShell). Ultra-pico version.
# Finds Pico.ps1 on the install media or a USB stick and runs it from there, behind a black screen.
$pico = $null
for ($i = 0; $i -lt 12 -and -not $pico; $i++) {
    $pico = [IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and $_.Name -ne "$env:SystemDrive\" -and $_.DriveType -ne 'Network' } |
        ForEach-Object { "$($_.Name)Ultra-pico\Pico.ps1" } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $pico) { Start-Sleep -Seconds 5 }
}
if (-not $pico) {
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show('The Ultra-pico folder was not found on the USB or ISO. Debloat did not run.', 'Setup')
    return
}
# black screen until the setup window is up
$work = "$env:SystemDrive\tmp\UltraPico"
New-Item -ItemType Directory -Path $work -Force | Out-Null
Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Split-Path $pico)\Cover.ps1`" -Heartbeat `"$work\alive`""
Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$pico`""
