# Paste into Schneegans as a "system" custom script (PowerShell). It runs during setup, before any account exists.
#   $Machine  = whole PC
#   $User     = written into the default profile, so the first user and every later user start with it
#   $AtSignIn = applied once per user at their first sign-in, for values Windows overwrites in a new profile
param(
    [switch]$UserOnly,                        # used by Windows at each user's first sign-in
    [string]$TestRoot                         # testing: write everything under this HKEY_CURRENT_USER key instead
)

# ============ SETTINGS ============
# One line each:  @{ Key = 'path under the hive'; Name = 'value'; Type = 'DWord'; Value = 0 }
# Type is DWord, QWord, String, ExpandString, MultiString or Binary. Name = '' sets the key's default value.
$Machine = @(   # HKEY_LOCAL_MACHINE
    # Start menu without the Recommended section (Windows does not honor this on every edition)
    @{ Key = 'SOFTWARE\Policies\Microsoft\Windows\Explorer'; Name = 'HideRecommendedSection'; Type = 'DWord'; Value = 1 }
    # no default taskbar pins (Edge, Store, Outlook, File Explorer): Ultra unlocks this again when it is done
    @{ Key = 'SOFTWARE\Policies\Microsoft\Windows\Explorer'; Name = 'StartLayoutFile'; Type = 'ExpandString'; Value = 'C:\Windows\Setup\Scripts\TaskbarLayout.xml' }
    @{ Key = 'SOFTWARE\Policies\Microsoft\Windows\Explorer'; Name = 'LockedStartLayout'; Type = 'DWord'; Value = 1 }
    # new Outlook: no cloud-added taskbar pin (which installs it at sign-in), no install ordered by Windows Update,
    # and marked as removed so that updates leave it out. Has to be in place before the first account exists
    @{ Key = 'SOFTWARE\Policies\Microsoft\Windows\CloudContent'; Name = 'DisableCloudOptimizedContent'; Type = 'DWord'; Value = 1 }
    @{ Key = 'SOFTWARE\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe'; Name = 'BlockedOobeUpdaters'; Type = 'String'; Value = '["MS_Outlook"]' }
    @{ Key = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned\Microsoft.OutlookForWindows_8wekyb3d8bbwe'; Name = ''; Type = 'String'; Value = '' }
    # @{ Key = 'SYSTEM\CurrentControlSet\Control\FileSystem'; Name = 'LongPathsEnabled'; Type = 'DWord'; Value = 1 }
)
$User = @(      # HKEY_CURRENT_USER
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Start'; Name = 'AllAppsViewMode'; Type = 'DWord'; Value = 0 }        # category
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Start'; Name = 'ShowRecentList'; Type = 'DWord'; Value = 0 }         # recently added apps
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Start'; Name = 'ShowFrequentList'; Type = 'DWord'; Value = 0 }       # most used apps
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Start_TrackDocs'; Type = 'DWord'; Value = 0 }            # recent files
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Start_IrisRecommendations'; Type = 'DWord'; Value = 0 }  # tips and promotions
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Start_RecoPersonalizedSites'; Type = 'DWord'; Value = 0 } # websites
    # @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'HideFileExt'; Type = 'DWord'; Value = 0 }
)
$AtSignIn = @(  # HKEY_CURRENT_USER, set again as the user
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Start'; Name = 'AllAppsViewMode'; Type = 'DWord'; Value = 0 }
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Start'; Name = 'ShowRecentList'; Type = 'DWord'; Value = 0 }
    @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Start_TrackDocs'; Type = 'DWord'; Value = 0 }
    # @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Search'; Name = 'SearchboxTaskbarMode'; Type = 'DWord'; Value = 0 }
)
# ==================================

$ErrorActionPreference = 'Stop'
$log = if ($TestRoot) { Join-Path $env:TEMP 'UltraSettings.log' }
       elseif ($UserOnly) { Join-Path $env:TEMP 'UltraSettings.log' }
       else { 'C:\Windows\Setup\Scripts\UltraSettings.log' }
function Note($t) { Add-Content -LiteralPath $log -Value ('{0:u} {1}' -f (Get-Date), $t) }

function Set-List($Hive, $List) {
    foreach ($s in $List) {
        if (-not $s) { continue }
        try {
            $value = switch ($s.Type) {
                'DWord' { [int]$s.Value } 'QWord' { [long]$s.Value }
                'Binary' { , [byte[]]$s.Value } 'MultiString' { , [string[]]$s.Value }
                default { [string]$s.Value }
            }
            # creates the key if needed and leaves its other values alone
            [Microsoft.Win32.Registry]::SetValue("$Hive\$($s.Key)", $s.Name, $value, [Microsoft.Win32.RegistryValueKind]$s.Type)
            Note "OK    $Hive\$($s.Key) | $($s.Name)"
        } catch {
            Note "FAIL  $Hive\$($s.Key) | $($s.Name) : $($_.Exception.Message)"
        }
    }
}

$test = if ($TestRoot) { "HKEY_CURRENT_USER\$TestRoot" }

if ($UserOnly) {
    $hive = if ($test) { "$test\SignIn" } else { 'HKEY_CURRENT_USER' }
    Set-List $hive $AtSignIn
    return
}

# an empty taskbar layout; the one entry points nowhere on purpose, an empty list is not accepted
if (-not $TestRoot) {
    New-Item -ItemType Directory -Path 'C:\Windows\Setup\Scripts' -Force | Out-Null
    Set-Content -LiteralPath 'C:\Windows\Setup\Scripts\TaskbarLayout.xml' -Encoding UTF8 -Value @"
<?xml version="1.0" encoding="utf-8"?>
<LayoutModificationTemplate xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification" xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout" xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout" xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout" Version="1">
  <CustomTaskbarLayoutCollection PinListPlacement="Replace">
    <defaultlayout:TaskbarLayout>
      <taskbar:TaskbarPinList>
        <taskbar:DesktopApp DesktopApplicationLinkPath="#leaveempty" />
      </taskbar:TaskbarPinList>
    </defaultlayout:TaskbarLayout>
  </CustomTaskbarLayoutCollection>
</LayoutModificationTemplate>
"@
}

# whole PC
Set-List $(if ($test) { "$test\Machine" } else { 'HKEY_LOCAL_MACHINE' }) $Machine

# default profile: every account created from now on is a copy of it
if ($User.Count) {
    if ($test) {
        Set-List "$test\User" $User
    } else {
        & reg.exe load HKU\UltraDefault C:\Users\Default\NTUSER.DAT | Out-Null
        if ($LASTEXITCODE -ne 0) { Note 'FAIL  could not open the default profile' }
        else {
            try { Set-List 'HKEY_USERS\UltraDefault' $User }
            finally {
                [GC]::Collect(); [GC]::WaitForPendingFinalizers()
                & reg.exe unload HKU\UltraDefault | Out-Null
                if ($LASTEXITCODE -ne 0) { Note 'FAIL  could not close the default profile' }
            }
        }
    }
}

# ---- Ultra takes over from the very first sign-in ----
# Done here, before any account exists, so nothing that happens at sign-in can get in first or cut it off:
# the files are copied, a sign-in task is registered, and new profiles start with a black screen instead of
# the desktop. Ultra removes all of this again when it is done.
# Over the network there is no media to copy from: iVentoy fills in its address here when the PC boots.
# From a USB or ISO the placeholders stay as they are and nothing is downloaded.
function Get-UltraFromServer {
    $server = '$$VT_SERVER_IP$$'
    $port = '$$VT_HTTP_PORT$$'
    if ($server.StartsWith('$')) { return }
    $url = "http://${server}:$port/user/ultra/Ultra.zip"
    $work = Join-Path $env:TEMP 'ultra-download'
    $ProgressPreference = 'SilentlyContinue'
    foreach ($try in 1..6) {
        try {
            New-Item -ItemType Directory -Path $work -Force | Out-Null
            Invoke-WebRequest -Uri $url -OutFile "$work\Ultra.zip" -UseBasicParsing -TimeoutSec 600
            Expand-Archive -LiteralPath "$work\Ultra.zip" -DestinationPath "$work\files" -Force
            if (Test-Path "$work\files\Ultra\Ultra.ps1") { return "$work\files\Ultra" }
        } catch { Note "Download from $url failed: $($_.Exception.Message)" }
        Start-Sleep -Seconds 5
    }
}
function Install-Ultra {
    $media = foreach ($d in [IO.DriveInfo]::GetDrives()) {
        if (-not $d.IsReady -or $d.Name -eq "$env:SystemDrive\" -or $d.DriveType -eq 'Network') { continue }
        foreach ($path in "$($d.Name)Ultra", "$($d.Name)Ultra\Ultra") {
            if ((Test-Path "$path\Ultra.ps1") -and (Test-Path "$path\settings.json")) { $path }
        }
    }
    $source = $media | Select-Object -First 1
    if (-not $source) { $source = Get-UltraFromServer }
    if (-not $source) { Note 'Ultra not found on the media or the server during setup; the first sign-in script will look again'; return }

    $dest = "$env:SystemDrive\tmp\Ultra"
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    & icacls.exe $dest /inheritance:r /grant '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
    Copy-Item -Path "$source\*" -Destination $dest -Recurse -Force
    Get-ChildItem -LiteralPath $dest -Recurse -File | ForEach-Object { $_.IsReadOnly = $false }

    # default apps have to be imported now, before the first account is created
    if (Test-Path "$dest\Steps\SetDefaultApps.ps1") {
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dest\Steps\SetDefaultApps.ps1" -AtInstall
        Note "$(if ($LASTEXITCODE) { 'FAIL ' } else { 'OK   ' }) default apps: $($out -join ' ')"
    }

    Register-ScheduledTask -TaskName 'UltraResume' -Force `
        -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dest\Ultra.ps1`"") `
        -Trigger (New-ScheduledTaskTrigger -AtLogOn) `
        -Principal (New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-544' -RunLevel Highest) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 4 -ExecutionTimeLimit ([TimeSpan]::Zero)) | Out-Null

    & reg.exe load HKU\UltraDefault C:\Users\Default\NTUSER.DAT | Out-Null
    if ($LASTEXITCODE -ne 0) { Note 'FAIL  could not open the default profile for the black screen'; return }
    & reg.exe add 'HKU\UltraDefault\Software\Microsoft\Windows NT\CurrentVersion\Winlogon' /v Shell /t REG_SZ /f `
        /d "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $dest\Cover.ps1 -AsShell" | Out-Null
    & reg.exe unload HKU\UltraDefault | Out-Null
    try { Write-VolumeCache -DriveLetter $env:SystemDrive.Substring(0, 1) } catch { }
    Note "OK    Ultra installed from $source"
    New-Item -ItemType Directory -Path "$dest\logs" -Force | Out-Null
    Add-Content -LiteralPath "$dest\logs\Ultra.log" -Encoding UTF8 -Value ('{0:u} Installed during Windows setup from {1}' -f (Get-Date), $source)
}
if (-not $TestRoot) { try { Install-Ultra } catch { Note "FAIL  Ultra takeover: $($_.Exception.Message)" } }

# have Windows run the sign-in part once for every user (Active Setup)
if ($AtSignIn.Count -and -not $test) {
    $copy = 'C:\Windows\Setup\Scripts\UltraSettings.ps1'
    Copy-Item -LiteralPath $PSCommandPath -Destination $copy -Force
    $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Active Setup\Installed Components\UltraSettings'
    [Microsoft.Win32.Registry]::SetValue($key, 'StubPath',
        "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$copy`" -UserOnly")
    [Microsoft.Win32.Registry]::SetValue($key, 'Version', '1')
    Note 'Sign-in part registered for all users'
}
