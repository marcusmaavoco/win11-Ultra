param([switch]$Preview, [string]$OutFile = 'C:\ProgramData\Ultra\DefaultApps.xml',
    [switch]$UserOnly,                              # used by Windows at each user's first sign-in
    [switch]$AtInstall,                             # during Windows setup, before any account exists
    [switch]$FileManagerOnly,                       # only RustyFiles for folders, right after it is installed
    [string]$ClassesRoot = 'Software\Classes',      # testing only
    [string]$FileManager,                           # testing only
    [string]$SettingsDir = "$env:APPDATA\rustyfiles")   # testing only
# Default apps are imported while Windows installs (-AtInstall), so every account starts with them: Windows
# does not let a script change them for an account that already exists. After the installs the same script
# makes RustyFiles the file manager and, from the next sign-in, the shell.
# Exit 0 all set, 2 some skipped because the app is not installed.
$ErrorActionPreference = 'Stop'
$pf = $env:ProgramFiles
$pf86 = ${env:ProgramFiles(x86)}

# RustyFiles as the file manager: the same per-user keys its own "default file manager" switch writes
if (-not $FileManager) {
    $FileManager = "$pf\RustyFiles\current\rustyfiles.exe", "$pf\RustyFiles\rustyfiles.exe" |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
function Set-FileManager {
    # never point folders at a program that is not there
    if (-not $FileManager -or -not (Test-Path -LiteralPath $FileManager)) { return $false }
    $verbs = @{
        'Folder\shell\open\command'    = "`"$FileManager`" `"%1`""
        'Folder\shell\explore\command' = "`"$FileManager`" `"%1`""
        'CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}\shell\opennewwindow\command' = "`"$FileManager`""   # Win+E
    }
    $verbs['Directory\shell\open\command'] = "`"$FileManager`" `"%1`""
    $verbs['CLSID\{645FF040-5081-101B-9F08-00AA002F954E}\shell\open\command'] = "`"$FileManager`" `"shell:RecycleBinFolder`""
    $verbs['CLSID\{20D04FE0-3AEA-1069-A2D8-08002B30309D}\shell\open\command'] = "`"$FileManager`" `"shell:MyComputerFolder`""
    [Microsoft.Win32.Registry]::SetValue("HKEY_CURRENT_USER\$ClassesRoot\Directory\shell", '', 'open')
    foreach ($v in $verbs.GetEnumerator()) {
        $key = "HKEY_CURRENT_USER\$ClassesRoot\$($v.Key)"
        [Microsoft.Win32.Registry]::SetValue($key, '', $v.Value)
        [Microsoft.Win32.Registry]::SetValue($key, 'DelegateExecute', '')
    }
    $true
}

# RustyFiles' own settings: in place of Explorer, no tray icon, and its first-start question already answered
function Set-RustySettings {
    $path = Join-Path $SettingsDir 'settings.toml'
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $ours = [ordered]@{ catch_explorer_windows = 'true'; run_in_background = 'true'; hide_tray_icon = 'true'
        dock_enabled = 'true'; first_start_ms = "$now"; background_offered = 'true' }
    $old = @(if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Encoding UTF8 })
    # top-level keys come before the first [table], so ours go on top
    $kept = @($old | Where-Object { $_ -notmatch "^\s*($($ours.Keys -join '|'))\s*=" })
    New-Item -ItemType Directory -Path $SettingsDir -Force | Out-Null
    $lines = @($ours.GetEnumerator() | ForEach-Object { "$($_.Key) = $($_.Value)" }) + $kept
    [IO.File]::WriteAllLines($path, [string[]]$lines)
}
if ($UserOnly) { if (Set-FileManager) { Set-RustySettings }; exit 0 }

# ProgId = one the app registers itself; Exe only = Ultra registers one for it
$defaults = @(
    @{ App = 'Google Chrome'; ProgId = 'ChromeHTML'; Exe = "$pf\Google\Chrome\Application\chrome.exe"
       Types = 'http', 'https', '.htm', '.html' }
    @{ App = 'Google Chrome'; ProgId = 'ChromePDF'; Exe = "$pf\Google\Chrome\Application\chrome.exe"
       Types = @('.pdf') }
    @{ App = 'Notepad++'; Own = 'Ultra.Text'; Exe = "$pf\Notepad++\notepad++.exe"
       Types = '.txt', '.log', '.ini', '.cfg', '.conf', '.md', '.json', '.xml', '.yml', '.yaml' }
    @{ App = 'MPC-HC (K-Lite)'; Own = 'Ultra.Media'; Exe = "$pf86\K-Lite Codec Pack\MPC-HC64\mpc-hc64.exe"
       Types = '.mp4', '.mkv', '.avi', '.mov', '.wmv', '.webm', '.mp3', '.flac', '.wav', '.m4a' }
    # the types RustyFiles opens as folders; they keep the zip folder icon
    @{ App = 'RustyFiles'; Own = 'Ultra.Archive'; Exe = "$pf\RustyFiles\current\rustyfiles.exe"; Icon = "$env:SystemRoot\system32\zipfldr.dll"
       Types = '.zip', '.7z', '.rar', '.tar', '.tgz', '.txz', '.tzst', '.tbz2', '.tbz', '.gz', '.bz2', '.xz', '.zst' }
)

$lines = @(); $missing = @()
if ($FileManagerOnly) { $defaults = @() }
foreach ($d in $defaults) {
    # during setup nothing is installed yet: the names are registered where the apps will be
    if (-not $Preview -and -not $AtInstall -and -not (Test-Path -LiteralPath $d.Exe)) { $missing += $d.App; continue }
    $progId = $d.ProgId
    if ($d.Own -or $AtInstall) {
        if ($d.Own) { $progId = $d.Own }
        if (-not $Preview) {
            [Microsoft.Win32.Registry]::SetValue("HKEY_LOCAL_MACHINE\SOFTWARE\Classes\$progId\shell\open\command", '', "`"$($d.Exe)`" `"%1`"")
            [Microsoft.Win32.Registry]::SetValue("HKEY_LOCAL_MACHINE\SOFTWARE\Classes\$progId\DefaultIcon", '', $(if ($d.Icon) { "$($d.Icon),0" } else { "`"$($d.Exe)`",0" }))
        }
    }
    foreach ($type in $d.Types) {
        $lines += "  <Association Identifier=`"$type`" ProgId=`"$progId`" ApplicationName=`"$($d.App)`" />"
    }
}
if (-not $FileManagerOnly) {
if (-not $lines) { 'None of the apps is installed, no defaults set'; exit 1 }

New-Item -ItemType Directory -Path (Split-Path $OutFile) -Force | Out-Null
@('<?xml version="1.0" encoding="UTF-8"?>', '<DefaultAssociations Version="1">') + $lines + '</DefaultAssociations>' |
    Set-Content -LiteralPath $OutFile -Encoding UTF8
if (-not $Preview) {
    # no "You have new apps that can open this type of file" question
    [Microsoft.Win32.Registry]::SetValue('HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Explorer', 'NoNewAppAlert', 1)
    $result = & dism.exe /Online "/Import-DefaultAppAssociations:$OutFile"
    if ($LASTEXITCODE) { "Importing the default apps failed: $result"; if ($AtInstall) { exit 1 }; $missing += 'file types' }
}
}
if ($AtInstall) { "$($lines.Count) default file types imported for every new account"; exit 0 }
if (-not $Preview) {
    if (Set-FileManager) {
        Set-RustySettings
        # Ultra.ps1 puts this in Explorer's place before the last restart (RustyFiles' own watchdog, which gives
        # Explorer back after crashes or when Shift is held at sign-in)
        $guard = Join-Path (Split-Path $FileManager) 'rustyfiles-shellguard.exe'
        if (Test-Path -LiteralPath $guard) { Set-Content -LiteralPath (Join-Path $PSScriptRoot '..\rustyfiles-shell') -Value $guard -Encoding UTF8 }
        else { $missing += 'RustyFiles as the shell (its watchdog file is not there)' }
        # other and future users get it at their first sign-in (Active Setup)
        $copy = 'C:\ProgramData\Ultra\SetDefaultApps.ps1'
        New-Item -ItemType Directory -Path (Split-Path $copy) -Force | Out-Null
        Copy-Item -LiteralPath $PSCommandPath -Destination $copy -Force
        $setup = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Active Setup\Installed Components\UltraFileManager'
        [Microsoft.Win32.Registry]::SetValue($setup, 'StubPath',
            "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$copy`" -UserOnly")
        [Microsoft.Win32.Registry]::SetValue($setup, 'Version', '1')
    } else { $missing += 'RustyFiles' }
}
if ($FileManagerOnly -and -not $missing) { 'RustyFiles is the file manager'; exit 0 }
if ($missing) { "Defaults set, except for: $(($missing | Select-Object -Unique) -join ', ')"; exit 2 }
"$($lines.Count) default file types set, RustyFiles is the file manager"
exit 0
