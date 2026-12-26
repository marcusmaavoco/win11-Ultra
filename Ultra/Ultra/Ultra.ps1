#Requires -Version 5.1
<#
  Ultra: restore point -> debloat -> apps, with a progress window.
  Survives restarts. -DryRun shows the window and changes nothing on the PC.
#>
param(
    [switch]$DryRun,
    [switch]$FakeRestart,      # DryRun only: pretend debloat needs a restart
    [string]$Snapshot          # DryRun only: save pictures of the window (<name> while running, <name>.done.png)
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$Root = $PSScriptRoot
$Work = if ($DryRun) { Join-Path $env:TEMP 'ultra-dryrun' } else { $Root }
$LogFile = Join-Path $Work 'Ultra.log'      # one log for the whole setup
$RunDir = Join-Path $Work 'run'             # the running step writes here; it is moved into the log
$StateFile = Join-Path $Work 'state.json'
$TaskName = 'UltraResume'
New-Item -ItemType Directory -Path $RunDir -Force | Out-Null

function Add-Log([string[]]$Lines) {
    if ($Lines) { Add-Content -LiteralPath $LogFile -Value ($Lines -replace "`0") -Encoding UTF8 }
}
function Write-Log([string]$Text) { Add-Log ('{0:u} {1}' -f (Get-Date), $Text) }
# programs write to their redirected output in the console's code page
$ConsoleEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $DryRun -and -not $isAdmin) {
    [void][Windows.Forms.MessageBox]::Show('Ultra must run as administrator. Use -DryRun to preview.', 'Ultra')
    exit 1
}

$created = $false
$mutex = New-Object Threading.Mutex($true, $(if ($DryRun) { 'UltraScriptDryRun' } else { 'Global\UltraScript' }), [ref]$created)
if (-not $created) { exit 0 }

Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public static class UltraLock {
    delegate IntPtr Proc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, Proc p, IntPtr mod, uint thread);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("kernel32.dll", CharSet = CharSet.Auto)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll", EntryPoint = "GetWindowThreadProcessId")] static extern uint WindowProcess(IntPtr h, out uint pid);

    // taskbars of all screens; Explorer creates new ones when it restarts, so this is repeated
    public static void Taskbar(bool show) {
        foreach (string cls in new[] { "Shell_TrayWnd", "Shell_SecondaryTrayWnd" }) {
            IntPtr h = IntPtr.Zero;
            while ((h = FindWindowEx(IntPtr.Zero, h, cls, null)) != IntPtr.Zero) ShowWindow(h, show ? 5 : 0);
        }
    }
    // put the window on top and take the focus back, which also closes an open Start menu
    public static void Front(IntPtr window) {
        SetWindowPos(window, (IntPtr)(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0040);
        IntPtr current = GetForegroundWindow();
        if (current == window) return;
        // an open Start menu or search box sits above every window: close it with Esc
        uint pid; WindowProcess(current, out pid);
        try {
            string name = Process.GetProcessById((int)pid).ProcessName;
            if (name == "StartMenuExperienceHost" || name == "SearchHost" || name == "SearchApp") {
                keybd_event(0x1B, 0, 0, UIntPtr.Zero); keybd_event(0x1B, 0, 2, UIntPtr.Zero);
            }
        } catch (ArgumentException) { }
        uint other = GetWindowThreadProcessId(current, IntPtr.Zero), me = GetCurrentThreadId();
        // Windows only lets a process take the focus after input of its own: tap Alt
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);
        if (other != me) AttachThreadInput(me, other, true);
        SetForegroundWindow(window);
        if (other != me) AttachThreadInput(me, other, false);
    }
    static IntPtr hook = IntPtr.Zero;
    static Proc proc = Callback;
    public static bool UnlockRequested;
    static bool Down(Keys k) { return (GetAsyncKeyState((int)k) & 0x8000) != 0; }
    static IntPtr Callback(int code, IntPtr w, IntPtr l) {
        if (code >= 0) {
            Keys key = (Keys)Marshal.ReadInt32(l);
            bool alt = (Marshal.ReadInt32(l, 8) & 0x20) != 0;
            bool ctrl = Down(Keys.ControlKey);
            if (key == Keys.U && ctrl && alt && Down(Keys.ShiftKey)) { UnlockRequested = true; return (IntPtr)1; }
            if (key == Keys.LWin || key == Keys.RWin ||
                (alt && (key == Keys.Tab || key == Keys.Escape || key == Keys.F4)) ||
                (ctrl && key == Keys.Escape)) return (IntPtr)1;
        }
        return CallNextHookEx(hook, code, w, l);
    }
    public static void On() {
        if (hook != IntPtr.Zero) return;
        using (var m = Process.GetCurrentProcess().MainModule)
            hook = SetWindowsHookEx(13, proc, GetModuleHandle(m.ModuleName), 0);
    }
    public static void Off() {
        if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
    }
}
'@

# ---------- settings and state ----------
$Settings = Get-Content -LiteralPath (Join-Path $Root 'settings.json') -Raw | ConvertFrom-Json
# a line for every start, and for a crash before the window is up: without these a failed resume leaves no trace
Write-Log "Ultra started$(if (Test-Path -LiteralPath $StateFile) { ' again (resuming)' })"
trap { Write-Log "ERROR at start: $_ $($_.ScriptStackTrace)"; break }
$Resumed = -not $DryRun -and (Test-Path -LiteralPath $StateFile)
$State = @{ results = @{}; attempts = @{}; restarts = 0; userOnce = [bool]$DryRun; firstLogon = $false }
if (Test-Path -LiteralPath $StateFile) {
    try {
        $saved = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $saved.results.PSObject.Properties) { $State.results[$p.Name] = $p.Value }
        foreach ($p in $saved.attempts.PSObject.Properties) { $State.attempts[$p.Name] = $p.Value }
        $State.restarts = [int]$saved.restarts
        if ($saved.userOnce) { $State.userOnce = $true }
        if ($saved.firstLogon) { $State.firstLogon = $true }
    } catch { Write-Log "The saved progress was damaged, starting the steps over: $($_.Exception.Message)" }
}
# written through to the disk, so that pulling the power cannot leave an empty file
function Save-State {
    $tmp = "$StateFile.tmp"
    $bytes = [Text.Encoding]::UTF8.GetBytes(($State | ConvertTo-Json -Depth 5))
    $file = [IO.File]::Create($tmp)
    try { $file.Write($bytes, 0, $bytes.Length); $file.Flush($true) } finally { $file.Dispose() }
    Move-Item -LiteralPath $tmp -Destination $StateFile -Force
}
function Sync-Disk {
    if ($DryRun) { return }
    try {
        [Microsoft.Win32.Registry]::CurrentUser.Flush(); [Microsoft.Win32.Registry]::LocalMachine.Flush()
        Write-VolumeCache -DriveLetter $env:SystemDrive.Substring(0, 1)
    } catch { Write-Log "Could not flush to disk: $($_.Exception.Message)" }
}

# The answer file's own account script (dark mode, wallpaper, Explorer restart) is queued as a RunOnce entry,
# which Windows runs some time after the desktop is up: in the middle of setup. Ultra takes it over.
$UserOnce = 'C:\Windows\Setup\Scripts\UserOnce.ps1'
if ($Resumed -and -not (Test-Path (Join-Path $Root 'firstlogon-done')) -and (Test-Path 'C:\Windows\Setup\Scripts\FirstLogon.ps1')) { $State.firstLogon = $true }
if (-not $DryRun) {
    $runOnce = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
    $queued = (Get-ItemProperty -Path $runOnce -Name UnattendedSetup -ErrorAction SilentlyContinue).UnattendedSetup
    if ($queued -match 'UserOnce\.ps1') {
        $State.userOnce = $true; Save-State
        Remove-ItemProperty -Path $runOnce -Name UnattendedSetup
    }
}
# ---------- steps ----------
function New-Step($Id, $Stage, $Name, $Arguments, $Minutes, $Skip, $Exe = 'powershell.exe') {
    [pscustomobject]@{ Id = $Id; Stage = $Stage; Name = $Name; Args = $Arguments; Minutes = $Minutes; Skip = $Skip; Exe = $Exe }
}
function PsFile([string]$Path, [string]$Extra = '') { "-NoProfile -ExecutionPolicy Bypass -File `"$Path`" $Extra" }

$Steps = New-Object Collections.ArrayList
if ($Settings.restorePoint) {
    [void]$Steps.Add((New-Step 'restore' 'Safety' 'Registry backup and restore point' (PsFile "$Root\Steps\RestorePoint.ps1") 15 $null))
}

$FirstLogon = 'C:\Windows\Setup\Scripts\FirstLogon.ps1'
$FirstLogonDone = Join-Path $Root 'firstlogon-done'     # written by Launcher.ps1, the last of those scripts
if ($State.firstLogon) {
    [void]$Steps.Add((New-Step 'firstlogon' 'Windows' 'Finish first sign-in scripts' (PsFile $FirstLogon) 20 $null))
}
if ($State.userOnce) {
    [void]$Steps.Add((New-Step 'useronce' 'Windows' 'Account settings (dark mode)' (PsFile $UserOnce) 10 $null))
}

$w11 = "$Root\Debloat\Win11Debloat\Win11Debloat.ps1"
$w11cfg = "$Root\Debloat\Win11Debloat-Config.json"
if ($Settings.win11Debloat) {
    # Two runs of the same choices: the signed-in user (and the PC), then the default profile for new users.
    $skip = if (-not (Test-Path $w11) -or -not (Test-Path $w11cfg)) { 'No Win11Debloat-Config.json yet' }
    $skipNew = $skip
    $userCfg = Join-Path $Work 'config-signed-in-user.json'
    $newCfg = Join-Path $Work 'config-new-users.json'
    $featureCfg = Join-Path $Work 'config-windows-features.json'
    $featureNames = 'EnableWindowsSandbox', 'EnableWindowsSubsystemForLinux'
    $features = @()
    if (-not $skip) {
        try {
            $c = Get-Content -LiteralPath $w11cfg -Raw | ConvertFrom-Json
            # who it applies to is decided here, not by what was picked when the config was exported
            foreach ($d in @($c.Deployment)) {
                if ($d.Name -eq 'UserSelectionIndex') { $d.Value = 0 }
                if ($d.Name -eq 'RestartExplorer') { $d.Value = $false }
            }
            $keep = @($c.Deployment | Where-Object Name -in 'SkipRegistryBackup', 'RestartExplorer')
            # Windows features need a restart, so they are held back for the last step
            $features = @($c.Tweaks | Where-Object { $_.Value -and $_.Name -in $featureNames })
            $c.Tweaks = @($c.Tweaks | Where-Object Name -notin $featureNames)
            if ($features.Count) {
                $f = [ordered]@{ Version = $c.Version; Tweaks = $features }
                if ($keep.Count) { $f.Deployment = $keep }
                $f | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $featureCfg -Encoding UTF8
            }
            $c | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $userCfg -Encoding UTF8
            # the first run already removes apps, so the second only carries settings
            $tweaks = @($c.Tweaks | Where-Object Value)
            if ($tweaks.Count) {
                $new = [ordered]@{ Version = $c.Version; Tweaks = $tweaks }
                if ($keep.Count) { $new.Deployment = $keep }
                $new | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $newCfg -Encoding UTF8
            } else { $skipNew = 'The config has no settings, only apps' }
        } catch {
            Write-Log "Config error: $($_.Exception.Message)"
            $skip = $skipNew = 'Win11Debloat-Config.json could not be read'
        }
    }
    [void]$Steps.Add((New-Step 'win11debloat' 'Debloat' 'Win11Debloat (this user and PC)' (PsFile $w11 "-CLI -Silent -Config `"$userCfg`"") 45 $skip))
    [void]$Steps.Add((New-Step 'win11debloat-new' 'Debloat' 'Win11Debloat (new users)' (PsFile $w11 "-CLI -Silent -Sysprep -Config `"$newCfg`"") 45 $skipNew))
    [void]$Steps.Add((New-Step 'checkapps' 'Debloat' 'Check removed apps' (PsFile "$Root\Steps\CheckRemovedApps.ps1" "-Config `"$w11cfg`"") 10 $skip))
}
if ($Settings.apps) {
    $apps = @(Get-Content -LiteralPath "$Root\Apps\apps.json" -Raw | ConvertFrom-Json | ForEach-Object { $_ } |
        Where-Object { $_.enabled -ne $false } | Where-Object {
            $pattern = $_.file
            $there = $_.winget -or $_.store -or $_.github -or $_.group -or
                @(Get-ChildItem -LiteralPath "$Root\Apps\Installers" -File -ErrorAction SilentlyContinue | Where-Object Name -match $pattern).Count
            if (-not $there) { Write-Log "$($_.name): not listed, no installer in Apps\Installers" }
            $there
        })
    if (-not $apps) { [void]$Steps.Add((New-Step 'apps' 'Apps' 'App installs' '' 0 'The app list is empty')) }
    else { [void]$Steps.Add((New-Step 'winget' 'Apps' 'Prepare winget' (PsFile "$Root\Steps\SetupWinget.ps1") 20 $null)) }
    # libraries first, apps may depend on them
    foreach ($category in 'Libraries', 'Apps') {
        foreach ($app in $apps | Where-Object category -eq $category) {
            [void]$Steps.Add((New-Step "app:$($app.name)" $category $app.name (PsFile "$Root\Steps\InstallApp.ps1" "-Name `"$($app.name)`"") 60 $null))
        }
    }
}
if ($Settings.apps -and $Settings.defaultApps) {
    [void]$Steps.Add((New-Step 'defaults' 'Finish' 'Default apps' (PsFile "$Root\Steps\SetDefaultApps.ps1") 5 $null))
}
[void]$Steps.Add((New-Step 'cleanup' 'Finish' 'Tidy startup, taskbar, desktop' '' 10 $null))
if ($features.Count) {
    [void]$Steps.Add((New-Step 'features' 'Finish' 'Windows features (Sandbox, Linux)' (PsFile $w11 "-CLI -Silent -Config `"$featureCfg`"") 30 $null))
}

# ---------- window: looks like a PowerShell console ----------
function Get-Color([string]$Hex) { [Drawing.ColorTranslator]::FromHtml($Hex) }
$Colors = @{
    back = Get-Color '#0C0C0C'; text = Get-Color '#CCCCCC'; dim = Get-Color '#767676'; head = Get-Color '#61D6D6'
    ok = Get-Color '#16C60C'; warn = Get-Color '#F9F1A5'; fail = Get-Color '#E74856'; run = Get-Color '#F2F2F2'
}
$Brushes = @{}; foreach ($k in @($Colors.Keys)) { $Brushes[$k] = New-Object Drawing.SolidBrush($Colors[$k]) }
$Font = New-Object Drawing.Font('Consolas', 11)
$TextFormat = New-Object Drawing.StringFormat([Drawing.StringFormat]::GenericTypographic)
$TextFormat.FormatFlags = $TextFormat.FormatFlags -bor [Drawing.StringFormatFlags]::NoWrap -bor [Drawing.StringFormatFlags]::MeasureTrailingSpaces
$TextFormat.Trimming = 'Character'

$Form = New-Object Windows.Forms.Form
$Form.Text = 'Ultra setup'
$Form.BackColor = $Colors.back
$Form.Font = $Font
# repaint without flicker
[Windows.Forms.Form].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance,NonPublic').SetValue($Form, $true, $null)
if ($DryRun) {
    $Form.ClientSize = New-Object Drawing.Size(1024, 720); $Form.StartPosition = 'CenterScreen'
    $Form.Text += ' (dry run - nothing is changed)'
} else {
    $Form.FormBorderStyle = 'None'; $Form.StartPosition = 'Manual'; $Form.TopMost = $true
    $Form.Bounds = [Windows.Forms.SystemInformation]::VirtualScreen
}

$Rows = @{}
foreach ($s in $Steps) { $Rows[$s.Id] = @{ stage = $s.Stage; name = $s.Name; result = 'Waiting'; detail = '' } }
$View = @{ title = 'Setting up Windows. Please do not turn off the PC.'; status = '' }

$Form.Add_Paint({
    param($sender, $e)
    $g = $e.Graphics
    $g.TextRenderingHint = 'ClearTypeGridFit'
    $line = $Font.GetHeight($g) + 3
    $char = $g.MeasureString('0000000000', $Font, 10000, $TextFormat).Width / 10
    $left = 32.0; $width = $Form.ClientSize.Width - 2 * $left
    $write = { param($text, $color, $x, $y, $w)
        $g.DrawString($text, $Font, $Brushes[$color], (New-Object Drawing.RectangleF($x, $y, $w, $line)), $TextFormat) }

    & $write $View.title 'run' $left 20 $width
    $done = @($Rows.Values | Where-Object { $_.result -notin 'Waiting', 'Running' }).Count
    $cells = 40
    $filled = [int][Math]::Floor($cells * $done / [Math]::Max($Rows.Count, 1))
    & $write ('[{0}{1}] {2}/{3}' -f ('#' * $filled), ('.' * ($cells - $filled)), $done, $Rows.Count) 'head' $left (20 + $line) $width
    & $write $View.status 'text' $left (20 + 2 * $line) $width

    # the list, scrolled so the current step stays in sight
    $list = New-Object Collections.ArrayList
    $stage = ''; $current = -1
    foreach ($s in $Steps) {
        $row = $Rows[$s.Id]
        if ($row.stage -ne $stage) { $stage = $row.stage; [void]$list.Add(@{ head = "== $stage" }) }
        [void]$list.Add($row)
        if ($current -lt 0 -and $row.result -in 'Waiting', 'Running') { $current = $list.Count - 1 }
    }
    $top = 20 + 3.5 * $line
    $room = [int][Math]::Floor(($Form.ClientSize.Height - $top - 12) / $line)
    if ($current -lt 0) { $current = $list.Count - 1 }
    $first = [Math]::Max(0, [Math]::Min($current - [int]($room * 0.6), $list.Count - $room))
    $y = $top
    for ($i = $first; $i -lt [Math]::Min($list.Count, $first + $room); $i++) {
        $item = $list[$i]
        if ($item.head) { & $write $item.head 'head' $left $y $width }
        else {
            $mark, $color = switch ($item.result) {
                'Done' { '[ OK ]', 'ok' } 'Failed' { '[FAIL]', 'fail' } 'Partly' { '[PART]', 'warn' }
                'Skipped' { '[SKIP]', 'dim' } 'Running' { '[ >> ]', 'warn' } default { '[    ]', 'dim' } }
            $name = if ($item.result -eq 'Waiting') { 'dim' } elseif ($item.result -eq 'Running') { 'run' } else { 'text' }
            & $write $mark $color ($left + 2 * $char) $y (7 * $char)
            & $write $item.name $name ($left + 10 * $char) $y (33 * $char)
            & $write $item.detail $(if ($item.result -eq 'Running') { 'run' } else { 'dim' }) ($left + 44 * $char) $y ($width - 44 * $char)
        }
        $y += $line
    }
})
$Form.Add_Resize({ $Form.Invalidate() })

function Show-Result($Id, $Result, $Detail) {
    $row = $Rows[$Id]; if (-not $row) { return }
    $row.result = $Result; $row.detail = "$Detail"; $Form.Invalidate()
}
function Set-Result($Id, $Result, $Detail) {
    $State.results[$Id] = @{ result = $Result; detail = "$Detail" }
    Save-State; Show-Result $Id $Result $Detail
    Write-Log "$Id : $Result $Detail"
}
function Save-Picture([string]$Path) {
    $bmp = New-Object Drawing.Bitmap($Form.Width, $Form.Height)
    $Form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $Form.Width, $Form.Height)))
    $bmp.Save($Path); $bmp.Dispose()
}
# ---------- lock, resume task, cleanup ----------
$PolicyKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\System'
function Enable-Lock {
    if ($DryRun -or -not $Settings.lockScreen) { return }
    [UltraLock]::On()
    New-Item -Path $PolicyKey -Force -ErrorAction SilentlyContinue | Out-Null
    Set-ItemProperty -Path $PolicyKey -Name DisableTaskMgr -Value 1 -Type DWord
    [void][UltraLock]::SetThreadExecutionState([uint32]2147483651)   # continuous, system, display
}
function Disable-Lock {
    if ($DryRun) { return }
    [UltraLock]::Off()
    [UltraLock]::Taskbar($true)
    Remove-ItemProperty -Path $PolicyKey -Name DisableTaskMgr -ErrorAction SilentlyContinue
    [void][UltraLock]::SetThreadExecutionState([uint32]2147483648)
    $Form.TopMost = $false
}
# After a restart or a forced power-off, sign-in shows a black screen and Ultra instead of the desktop
$ShellKey = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon'
function Enable-Shell {
    if ($DryRun -or -not $Settings.lockScreen -or -not (Test-Path "$Root\Cover.ps1")) { return }
    Set-ItemProperty -Path $ShellKey -Name Shell -Value "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Root\Cover.ps1`" -AsShell"
}
function Disable-Shell {
    if ($DryRun) { return }
    Remove-ItemProperty -Path $ShellKey -Name Shell -ErrorAction SilentlyContinue   # Cover.ps1 then starts Explorer
}
function Register-Resume {
    if ($DryRun) { return }
    try { . "$Root\Steps\AutoLogon.ps1"; Enable-AutoLogon $Settings.password; Write-Log 'Automatic sign-in is on until setup ends' }
    catch { Write-Log "Automatic sign-in could not be set: $($_.Exception.Message)" }
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    Register-ScheduledTask -TaskName $TaskName -Force `
        -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`"") `
        -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $user) `
        -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 4 -ExecutionTimeLimit ([TimeSpan]::Zero)) | Out-Null
}
function Disable-SignIn {
    if ($DryRun) { return }
    try { . "$Root\Steps\AutoLogon.ps1"; Disable-AutoLogon }
    catch { Write-Log "Automatic sign-in could not be turned off: $($_.Exception.Message)" }
}
function Unregister-Resume {
    if ($DryRun) { return }
    Set-Content -LiteralPath "$Root\done" -Value '' -ErrorAction SilentlyContinue
    # the black screen was also put into the profile new accounts are copied from
    foreach ($line in 'load HKU\UltraDefault C:\Users\Default\NTUSER.DAT',
                      'delete "HKU\UltraDefault\Software\Microsoft\Windows NT\CurrentVersion\Winlogon" /v Shell /f',
                      'unload HKU\UltraDefault') {
        Start-Process reg.exe -ArgumentList $line -WindowStyle Hidden -Wait
    }
    Disable-SignIn
    Disable-Shell
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
}
function Test-RebootPending {
    if ($DryRun) { return $false }
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
}

# ---------- engine ----------
$Run = @{ phase = 'wait'; proc = $null; step = $null; started = $null; reboot = $false; quiet = 0
          offset = 0; last = ''; startAt = $null
          waitStart = Get-Date; lastPoll = [DateTime]::MinValue; lastBeat = [DateTime]::MinValue; canClose = $false }

function Stop-Child {
    if ($Run.proc -and -not $Run.proc.HasExited) { & taskkill.exe /PID $Run.proc.Id /T /F 2>&1 | Out-Null }
    if ($Run.proc) { $Run.proc = $null; Close-Output }
}
function Restart-Desktop {
    if ($DryRun) { return }
    $session = (Get-Process -Id $PID).SessionId
    # Windows starts both again by itself; without Explorer running, Cover.ps1 starts it
    Get-Process StartMenuExperienceHost, explorer -ErrorAction SilentlyContinue |
        Where-Object SessionId -eq $session | Stop-Process -Force -ErrorAction SilentlyContinue
}
# success or failure, the window closes at once; the log has the details
function Complete-Run([string]$Message) {
    $Run.phase = 'finished'; $Run.canClose = $true
    Restart-Desktop; Unregister-Resume; Disable-Lock
    $all = @($State.results.Values)
    $summary = 'Done: {0}   Partly: {1}   Failed: {2}   Skipped: {3}' -f `
        @($all | Where-Object result -eq 'Done').Count, @($all | Where-Object result -eq 'Partly').Count,
        @($all | Where-Object result -eq 'Failed').Count, @($all | Where-Object result -eq 'Skipped').Count
    Write-Log "$Message $summary"
    if ($DryRun -and $Snapshot) { $View.title = $Message; $View.status = $summary; Save-Picture "$Snapshot.done.png" }
    $Form.Close()
}
function Restart-ForStep {
    $Run.phase = 'restarting'; $Run.canClose = $true
    $State.restarts++; Save-State
    $View.status = 'Restarting to finish changes. Setup continues after you sign in.'; $Form.Invalidate()
    Write-Log 'Restarting'
    Disable-SignIn
    Disable-Lock
    if ($DryRun) { $Form.Close(); return }
    & shutdown.exe /r /t 10 /c 'Setup will continue after restart.' | Out-Null
}
# lines that only repeat a counter are shown in the window but not logged
$Ticking = 'MB/s\s*$|\.\.\. \d+ s\s*$'
$Noise = 'Transcript (started|stopped)|^\*+\s*$'

function Move-Output([switch]$Final) {
    $path = "$RunDir\step.out"
    if (-not (Test-Path -LiteralPath $path)) { return }
    $stream = New-Object IO.FileStream($path, 'Open', 'Read', 'ReadWrite')
    try {
        [void]$stream.Seek($Run.offset, 'Begin')
        $text = (New-Object IO.StreamReader($stream, $ConsoleEncoding)).ReadToEnd()
    } finally { $stream.Dispose() }
    if (-not $Final) { $text = $text.Substring(0, $text.LastIndexOf("`n") + 1) }   # whole lines only
    if (-not $text) { return }
    $Run.offset += $ConsoleEncoding.GetByteCount($text)
    $lines = @($text -split "`r?`n" | Where-Object { $_.Trim() -and $_ -notmatch $Noise })
    if ($lines) { $Run.last = $lines[-1].Trim() }
    Add-Log @($lines | Where-Object { $_ -notmatch $Ticking })
}
function Close-Output {
    Move-Output -Final
    $errors = @(Get-Content -LiteralPath "$RunDir\step.err" -ErrorAction SilentlyContinue | Where-Object { $_.Trim() })
    if ($errors) { Add-Log (@('--- errors ---') + $errors); if (-not $Run.last) { $Run.last = $errors[-1].Trim() } }
    Remove-Item -LiteralPath "$RunDir\step.out", "$RunDir\step.err" -Force -ErrorAction SilentlyContinue
    # Win11Debloat keeps a log of its own; its output is already in ours
    if (-not $DryRun) { Remove-Item -LiteralPath "$Root\Debloat\Win11Debloat\Logs" -Recurse -Force -ErrorAction SilentlyContinue }
}

function Start-Step($s) {
    $State.attempts[$s.Id] = 1 + [int]$State.attempts[$s.Id]; Save-State
    Show-Result $s.Id 'Running' ''
    $View.status = "$($s.Stage): $($s.Name)"
    Add-Log @('', "==================== $($s.Stage): $($s.Name)  $('{0:u}' -f (Get-Date)) ====================")
    $exe = $s.Exe; $arguments = $s.Args
    if ($s.Id -eq 'cleanup') {
        $since = if (Test-Path -LiteralPath $LogFile) { (Get-Item -LiteralPath $LogFile).CreationTime.Ticks } else { 0 }
        $arguments = PsFile "$Root\Steps\Cleanup.ps1" "-Since $since -KeepList `"$DesktopList`""
    }
    if ($DryRun) {
        $sample = switch -regex ($s.Id) {
            'ArtCraft' { "'[3/17] VectorCraft: Downloading VectorCraft v1.4.0: 41 MB of 96 MB (43%) at 18.2 MB/s'; Start-Sleep 3; '17 of 17 ArtCraft apps installed'"; break }
            '^app:'    { "'Downloading: 45 MB of 120 MB (38%) at 21.4 MB/s'; Start-Sleep -Milliseconds 700; 'Installed from GitHub in 38 s (download 120 MB in 12 s, install 26 s)'" }
            default    { "Start-Sleep -Milliseconds 400; 'dry run'" }
        }
        $exe = 'powershell.exe'; $arguments = "-NoProfile -Command `"$sample`""
    }
    $empty = Join-Path $RunDir 'stdin.empty'
    if (-not (Test-Path $empty)) { New-Item -ItemType File -Path $empty | Out-Null }
    $Run.offset = 0; $Run.last = ''
    $p = Start-Process -FilePath $exe -ArgumentList $arguments -PassThru -WindowStyle Hidden `
        -RedirectStandardInput $empty -RedirectStandardOutput "$RunDir\step.out" -RedirectStandardError "$RunDir\step.err"
    $null = $p.Handle   # keeps ExitCode readable
    $Run.proc = $p; $Run.step = $s; $Run.started = Get-Date
}
function Complete-Step {
    $s = $Run.step; $code = $Run.proc.ExitCode; $Run.proc = $null
    Close-Output
    $last = $Run.last
    if ($s.Id -eq 'firstlogon') { Register-Resume }
    switch ($code) {
        0 { Set-Result $s.Id 'Done' $last }
        2 { Set-Result $s.Id 'Partly' $last }
        { $_ -in 3010, 1641 } { $Run.reboot = $true; Set-Result $s.Id 'Done' 'Needs restart' }
        default {
            if ($s.Id -eq 'restore') {
                Set-Result $s.Id 'Failed' $last
                Complete-Run "Stopped: the restore point failed, so setup did not continue. $last"
            } else { Set-Result $s.Id 'Failed' "Exit code $code. $last" }
        }
    }
    if ($FakeRestart -and $DryRun -and $s.Id -eq 'checkapps' -and $State.restarts -eq 0) { $Run.reboot = $true }
}# what is on the desktop before anything is installed; kept across restarts
$DesktopList = Join-Path $Work 'desktop-before.txt'
function Save-DesktopList {
    if (Test-Path -LiteralPath $DesktopList) { return }
    $folders = [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory')
    Set-Content -LiteralPath $DesktopList -Encoding UTF8 -Value @(Get-ChildItem -LiteralPath $folders -File -Force -ErrorAction SilentlyContinue | ForEach-Object FullName)
}
function Test-SchneegansBusy {
    if ($DryRun) { return $false }
    [bool](Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object {
        $_.ProcessId -ne $PID -and $_.CommandLine -match 'Setup\\Scripts\\(FirstLogon|UserOnce)\.ps1' })
}

function Show-Progress {
    Move-Output
    $s = $Run.step
    $ran = (Get-Date) - $Run.started
    $View.status = '{0}: {1}   ({2}:{3:00})' -f $s.Stage, $s.Name, [int][Math]::Floor($ran.TotalMinutes), $ran.Seconds
    if ($Run.last) { $Rows[$s.Id].detail = $Run.last; $View.status += "   $($Run.last)" }
    $Form.Invalidate()
}function Invoke-Tick {
    # tells Cover.ps1 that Ultra is on screen and alive
    if (-not $DryRun -and ((Get-Date) - $Run.lastBeat).TotalSeconds -ge 2) {
        $Run.lastBeat = Get-Date
        Set-Content -LiteralPath "$Root\alive" -Value '' -ErrorAction SilentlyContinue
    }
    if (-not $DryRun -and $Run.phase -in 'wait', 'run') {
        if ([UltraLock]::UnlockRequested) {
            Stop-Child; Complete-Run 'Stopped with the unlock keys. Some steps did not run.'; return
        }
        if ($Settings.lockScreen) { [UltraLock]::Taskbar($false); [UltraLock]::Front($Form.Handle) }
    }
    switch ($Run.phase) {
        'wait' {
            if ($Run.startAt) {
                $left = [int][Math]::Ceiling(($Run.startAt - (Get-Date)).TotalSeconds)
                if ($left -gt 0) { $View.status = "Starting in $left s"; $Form.Invalidate() }
                else { Save-DesktopList; Register-Resume; $Run.phase = 'run' }
                return
            }
            if (((Get-Date) - $Run.lastPoll).TotalSeconds -lt $(if ($DryRun) { 0 } else { 5 })) { return }
            $Run.lastPoll = Get-Date
            $View.status = 'Waiting for Windows sign-in scripts to finish...'; $Form.Invalidate()
            if (Test-SchneegansBusy) { $Run.quiet = 0 } else { $Run.quiet++ }
            $late = ((Get-Date) - $Run.waitStart).TotalMinutes -gt $Settings.waitForSetupScriptsMinutes
            $needed = if ($DryRun -or (Test-Path -LiteralPath $FirstLogonDone)) { 2 } else { 12 }
            if ($Run.quiet -ge $needed -or $late) { $Run.startAt = (Get-Date).AddSeconds(5) }
        }
        'run' {
            if ($Run.proc) {
                if ($Run.proc.HasExited) { Complete-Step; return }
                Show-Progress
                if (((Get-Date) - $Run.started).TotalMinutes -gt $Run.step.Minutes) {
                    Stop-Child; Set-Result $Run.step.Id 'Failed' "Timed out after $($Run.step.Minutes) minutes"
                }
                return
            }
            $next = $Steps | Where-Object { -not $State.results.ContainsKey($_.Id) } | Select-Object -First 1
            # restart only after every step, so signing in by hand is the very last thing
            if (-not $next -and $Run.step -and ($Run.reboot -or (Test-RebootPending))) {
                if ($State.restarts -lt $Settings.maxRestarts) { Restart-ForStep; return }
                Write-Log 'Restart limit reached'
            }
            if (-not $next) { Complete-Run 'Setup finished. Windows is ready.'; return }
            if ($next.Skip) { Set-Result $next.Id 'Skipped' $next.Skip; return }
            if ([int]$State.attempts[$next.Id] -ge 2) { Set-Result $next.Id 'Failed' 'Interrupted twice, not retried'; return }
            Start-Step $next
        }
    }
}

$Form.Add_FormClosing({ param($sender, $e) if (-not $Run.canClose -and -not $DryRun) { $e.Cancel = $true } })

$Timer = New-Object Windows.Forms.Timer
$Timer.Interval = 500
$Timer.Add_Tick({
    try {
        Invoke-Tick
        if ($DryRun -and $Snapshot) {
            if (-not $Run.shot -and $Run.step.Id -eq 'app:ArtCraft' -and $Run.last) { Save-Picture $Snapshot; $Run.shot = $true }
        }
    } catch {
        Write-Log "ERROR: $_ $($_.ScriptStackTrace)"
        $Timer.Stop(); Stop-Child
        Complete-Run "Setup stopped because of an error: $($_.Exception.Message)"
    }
})
try {
    # a step that was cut off by a restart or a power-off: keep what it had written
    if (Test-Path -LiteralPath "$RunDir\step.out") { $Run.offset = 0; Write-Log 'Output of the interrupted step:'; Close-Output }
    foreach ($s in $Steps) {
        if ($State.results.ContainsKey($s.Id)) { Show-Result $s.Id $State.results[$s.Id].result $State.results[$s.Id].detail }
    }
    Save-State
    Register-Resume
    Enable-Shell
    Sync-Disk
    # resuming: no waiting and no countdown
    if ($Resumed) { Save-DesktopList; $Run.phase = 'run' }
    $Form.Add_Shown({ Enable-Lock; $Form.Activate(); $Timer.Start() })
    [Windows.Forms.Application]::Run($Form)
} finally {
    $Timer.Stop()
    Disable-Lock
    $mutex.Dispose()
}
