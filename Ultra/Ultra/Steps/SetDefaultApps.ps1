param([switch]$Preview, [string]$OutFile = 'C:\ProgramData\Ultra\DefaultApps.xml',
    [switch]$UserOnly,                              # used by Windows at each user's first sign-in
    [string]$ClassesRoot = 'Software\Classes',      # testing only
    [string]$FileManager)                           # testing only
# Sets default apps with Windows' own policy, which every user gets at sign-in (existing and new).
# Each default is applied once, so people can still change it afterwards.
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
    foreach ($v in $verbs.GetEnumerator()) {
        $key = "HKEY_CURRENT_USER\$ClassesRoot\$($v.Key)"
        [Microsoft.Win32.Registry]::SetValue($key, '', $v.Value)
        [Microsoft.Win32.Registry]::SetValue($key, 'DelegateExecute', '')
    }
    $true
}
if ($UserOnly) { $null = Set-FileManager; exit 0 }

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
)

$lines = @(); $missing = @()
foreach ($d in $defaults) {
    if (-not $Preview -and -not (Test-Path -LiteralPath $d.Exe)) { $missing += $d.App; continue }
    $progId = $d.ProgId
    if ($d.Own) {
        $progId = $d.Own
        if (-not $Preview) {
            [Microsoft.Win32.Registry]::SetValue("HKEY_LOCAL_MACHINE\SOFTWARE\Classes\$progId\shell\open\command", '', "`"$($d.Exe)`" `"%1`"")
            [Microsoft.Win32.Registry]::SetValue("HKEY_LOCAL_MACHINE\SOFTWARE\Classes\$progId\DefaultIcon", '', "`"$($d.Exe)`",0")
        }
    }
    foreach ($type in $d.Types) {
        $lines += "  <Association Identifier=`"$type`" ProgId=`"$progId`" ApplicationName=`"$($d.App)`" Suggested=`"true`" />"
    }
}
if (-not $lines) { 'None of the apps is installed, no defaults set'; exit 1 }

New-Item -ItemType Directory -Path (Split-Path $OutFile) -Force | Out-Null
@('<?xml version="1.0" encoding="UTF-8"?>', '<DefaultAssociations Version="1">') + $lines + '</DefaultAssociations>' |
    Set-Content -LiteralPath $OutFile -Encoding UTF8
if (-not $Preview) {
    [Microsoft.Win32.Registry]::SetValue('HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\System',
        'DefaultAssociationsConfiguration', $OutFile)
}
if (-not $Preview) {
    if (Set-FileManager) {
        # other and future users get it at their first sign-in (Active Setup)
        $copy = 'C:\ProgramData\Ultra\SetDefaultApps.ps1'
        Copy-Item -LiteralPath $PSCommandPath -Destination $copy -Force
        $setup = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Active Setup\Installed Components\UltraFileManager'
        [Microsoft.Win32.Registry]::SetValue($setup, 'StubPath',
            "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$copy`" -UserOnly")
        [Microsoft.Win32.Registry]::SetValue($setup, 'Version', '1')
    } else { $missing += 'RustyFiles' }
}
if ($missing) { "Defaults set, except for: $(($missing | Select-Object -Unique) -join ', ') (not installed)"; exit 2 }
"$($lines.Count) default file types set, active from the next sign-in"
exit 0
