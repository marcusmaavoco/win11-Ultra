param(
    [long]$Since,          # close apps the installs started after this moment (ticks)
    [string]$KeepList,     # the shortcuts that were on the desktop before the installs
    [switch]$InUse,        # someone is at the PC: leave what they opened from the desktop
    [switch]$Preview       # only say what would be turned off
)
# Nothing starts by itself after setup. Entries are switched off the way Task Manager does it,
# so each one can be switched on again there. Also releases the taskbar layout lock.
$ErrorActionPreference = 'Stop'
$off = New-Object Collections.ArrayList
$disabled = [byte[]](3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
$version = 'Software\Microsoft\Windows\CurrentVersion'

function Disable-Entry($Hive, $List, $Name) {
    [void]$off.Add($Name)
    if ($Preview) { return }
    $key = "${Hive}:\$version\Explorer\StartupApproved\$List"
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    New-ItemProperty -Path $key -Name $Name -Value $disabled -PropertyType Binary -Force | Out-Null
}

# Run keys
foreach ($run in @(@('HKCU', "$version\Run", 'Run'), @('HKLM', "$version\Run", 'Run'),
                   @('HKLM', 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'Run32'))) {
    $key = Get-Item -Path "$($run[0]):\$($run[1])" -ErrorAction SilentlyContinue
    foreach ($name in $key.Property) { if ($name -ne '(default)') { Disable-Entry $run[0] $run[2] $name } }
}
# Startup folders
foreach ($folder in @(@('HKCU', 'Startup'), @('HKLM', 'CommonStartup'))) {
    Get-ChildItem -LiteralPath ([Environment]::GetFolderPath($folder[1])) -File -ErrorAction SilentlyContinue |
        Where-Object Name -ne 'desktop.ini' | ForEach-Object { Disable-Entry $folder[0] 'StartupFolder' $_.Name }
}
# Store-style apps
$appData = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
foreach ($package in Get-AppxPackage) {
    try {
        $manifest = [xml](Get-Content -LiteralPath (Join-Path $package.InstallLocation 'AppxManifest.xml') -Raw)
        foreach ($task in $manifest.SelectNodes('//*[local-name()="StartupTask"]')) {
            [void]$off.Add($package.Name)
            if ($Preview) { continue }
            $key = "$appData\$($package.PackageFamilyName)\$($task.TaskId)"
            if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
            New-ItemProperty -Path $key -Name State -Value 1 -PropertyType DWord -Force | Out-Null
        }
    } catch { }
}

# desktop shortcuts the installers added. Ones that were there before (made by the setup scripts
# or Windows) stay; without the list nothing is removed. Only shortcuts, never other files.
function Remove-NewShortcuts([string[]]$Folders, [string]$List) {
    if (-not $List -or -not (Test-Path -LiteralPath $List)) { return }
    $keep = @(Get-Content -LiteralPath $List -Encoding UTF8)
    Get-ChildItem -LiteralPath $Folders -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in '.lnk', '.url' -and $_.FullName -notin $keep } | ForEach-Object {
            try { Remove-Item -LiteralPath $_.FullName -Force; "Removed desktop shortcut: $($_.BaseName)" }
            catch { "Could not remove $($_.Name): $($_.Exception.Message)" }
        }
}
if (-not $Preview) {
    Remove-NewShortcuts ([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory')) $KeepList
}

if (-not $Preview) {
    # Windows' own "reopen my apps after a restart"
    Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon' -Name RestartApps -Value 0 -Type DWord
    # the empty taskbar is in place: let people pin their own again
    $policy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer'
    if (Test-Path $policy) { Set-ItemProperty -Path $policy -Name LockedStartLayout -Value 0 -Type DWord }
}

# Windows can bring the new Outlook back after sign-in: remove it once more, and its install order
if (-not $Preview) {
    # its taskbar pin first: the verb is only there while the app still is
    try {
        $apps = (New-Object -ComObject Shell.Application).NameSpace('shell:AppsFolder')
        foreach ($item in @($apps.Items() | Where-Object Path -like 'Microsoft.OutlookForWindows_*')) {
            foreach ($verb in @($item.Verbs() | Where-Object { $_.Name.Replace('&', '') -eq 'Unpin from taskbar' })) {
                $verb.DoIt(); 'Unpinned Outlook from the taskbar'
            }
        }
    } catch { "Could not unpin Outlook: $($_.Exception.Message)" }
    try {
        Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq 'Microsoft.OutlookForWindows' |
            Remove-AppxProvisionedPackage -Online -AllUsers | Out-Null
        Get-AppxPackage -AllUsers -Name 'Microsoft.OutlookForWindows' | Remove-AppxPackage -AllUsers
        foreach ($queue in 'UScheduler_Oobe', 'UScheduler') {
            Remove-Item -Path "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\Orchestrator\$queue\OutlookUpdate" -Recurse -Force -ErrorAction SilentlyContinue
        }
    } catch { "Could not remove Outlook: $($_.Exception.Message)" }
}

# apps that opened themselves after installing (services and Windows programs are left alone)
if ($Since -and -not $Preview) {
    $start = New-Object DateTime($Since)
    $session = (Get-Process -Id $PID).SessionId
    $places = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA)
    $parents = @{}; $shells = @{}
    if ($InUse) {
        foreach ($p in Get-CimInstance Win32_Process) {
            $parents[[int]$p.ProcessId] = [int]$p.ParentProcessId
            if ($p.Name -in 'explorer.exe', 'rustyfiles.exe') { $shells[[int]$p.ProcessId] = $true }
        }
    }
    # started from the desktop or Start menu, directly or through another program
    function Test-Opened([int]$Id) {
        for ($depth = 0; $depth -lt 8 -and $parents.ContainsKey($Id); $depth++) {
            $Id = $parents[$Id]
            if ($shells[$Id]) { return $true }
        }
        $false
    }
    Get-Process | Where-Object { $_.SessionId -eq $session -and -not (Test-Opened $_.Id) } | ForEach-Object {
        try {
            $path = $_.Path
            if ($path -and $_.StartTime -gt $start -and ($places | Where-Object { $path.StartsWith("$_\", 'OrdinalIgnoreCase') }) -and
                $path -notmatch '\\Microsoft\\|\\WindowsApps\\Microsoft\.|\\WindowsPowerShell\\|vdagent') {
                Stop-Process -Id $_.Id -Force
                "Closed $($_.ProcessName)"
            }
        } catch { }
    }
}
$names = @($off | Select-Object -Unique)
"$($names.Count) startup entries turned off$(if ($names) { ": $($names -join ', ')" })"
exit 0