# Paste into Schneegans as the LAST "first logon" custom script (PowerShell).
# Finds Ultra.ps1 on the install media or add-on media, copies the folder to C:, starts it hidden.
$dest = "$env:SystemDrive\tmp\Ultra"
New-Item -ItemType Directory -Path $dest -Force | Out-Null
# Ultra runs as administrator from here, so only administrators may change it
& icacls.exe $dest /inheritance:r /grant '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
New-Item -ItemType Directory -Path "$dest\logs" -Force | Out-Null
$log = "$dest\logs\Ultra.log"      # the one log of the whole setup
# this is the last first sign-in script: Ultra reads the marker to know they all ran
Set-Content -LiteralPath "$dest\firstlogon-done" -Value ''
function Note($t) { Add-Content -LiteralPath $log -Value ('{0:u} {1}' -f (Get-Date), $t) -Encoding UTF8 }

# normally already copied and started during Windows setup (SystemSettings.ps1); this is the fallback
if ((Test-Path "$dest\Ultra.ps1") -and (Get-ScheduledTask -TaskName 'UltraResume' -ErrorAction SilentlyContinue)) { return }

function Find-Ultra {
    $usb = @(Get-Disk -ErrorAction SilentlyContinue | Where-Object BusType -eq 'USB' |
        Get-Partition -ErrorAction SilentlyContinue | Where-Object DriveLetter | ForEach-Object { "$($_.DriveLetter):\" })
    $found = foreach ($d in [IO.DriveInfo]::GetDrives()) {
        $root = $d.RootDirectory.FullName
        if (-not $d.IsReady -or $root -eq "$env:SystemDrive\" -or $d.DriveType -eq 'Network') { continue }
        $isSetupMedia = Test-Path -LiteralPath (Join-Path $root 'autounattend.xml')
        if (-not ($isSetupMedia -or $d.DriveType -in 'Removable', 'CDRom' -or $root -in $usb)) { continue }

        $level = @(Get-Item -LiteralPath $root -Force)
        foreach ($depth in 0..2) {
            foreach ($dir in $level) {
                if ((Test-Path -LiteralPath (Join-Path $dir.FullName 'Ultra.ps1')) -and
                    (Test-Path -LiteralPath (Join-Path $dir.FullName 'settings.json'))) {
                    [pscustomobject]@{ Path = $dir.FullName; Depth = $depth; Rank = [int](-not $isSetupMedia) }
                }
            }
            if ($depth -lt 2) {
                $level = @($level | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue })
            }
        }
    }
    $found | Sort-Object Rank, Depth, Path | Select-Object -First 1
}

$hit = $null
for ($i = 0; $i -lt 12 -and -not $hit; $i++) {
    $hit = Find-Ultra
    if (-not $hit) { Start-Sleep -Seconds 5 }
}
if (-not $hit) {
    Note 'Ultra.ps1 not found on any media'
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show('The Ultra folder was not found on the USB or ISO. Debloat and apps did not run.', 'Setup')
    return
}
Note "Using $($hit.Path)"
# black screen while the files are copied and Ultra starts
$cover = Join-Path $hit.Path 'Cover.ps1'
if (Test-Path -LiteralPath $cover) {
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$cover`" -Heartbeat `"$dest\alive`""
}
Copy-Item -Path (Join-Path $hit.Path '*') -Destination $dest -Recurse -Force
# media files are often read-only
Get-ChildItem -LiteralPath $dest -Recurse -File | ForEach-Object { $_.IsReadOnly = $false }
# on disk before anything else happens: a forced power-off must not leave half-written scripts
try { Write-VolumeCache -DriveLetter $env:SystemDrive.Substring(0, 1) } catch { Note "Could not flush to disk: $($_.Exception.Message)" }
Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dest\Ultra.ps1`""
