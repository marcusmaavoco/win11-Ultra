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
    # @{ Key = 'SYSTEM\CurrentControlSet\Control\FileSystem'; Name = 'LongPathsEnabled'; Type = 'DWord'; Value = 1 }
)
$User = @(      # HKEY_CURRENT_USER
    # @{ Key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'HideFileExt'; Type = 'DWord'; Value = 0 }
)
$AtSignIn = @(  # HKEY_CURRENT_USER, set again as the user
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
