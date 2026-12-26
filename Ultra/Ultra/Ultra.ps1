#Requires -Version 5.1
<#
  Ultra: restore point -> debloat -> apps, with a progress window.
  Survives restarts. -DryRun shows the window and changes nothing on the PC.
#>
param(
    [switch]$DryRun,
    [switch]$AutoClose,        # DryRun only: close when finished
    [switch]$FakeRestart,      # DryRun only: pretend debloat needs a restart
    [string]$Snapshot          # DryRun only: save a picture of the final window
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$Root = $PSScriptRoot
$Work = if ($DryRun) { Join-Path $env:TEMP 'ultra-dryrun' } else { $Root }
$LogDir = Join-Path $Work 'logs'
$StateFile = Join-Path $Work 'state.json'
$TaskName = 'UltraResume'
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null

function Write-Log([string]$Text) {
    Add-Content -LiteralPath (Join-Path $LogDir 'ultra.log') -Value ('{0:u} {1}' -f (Get-Date), $Text)
}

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
$State = @{ results = @{}; attempts = @{}; restarts = 0 }
if (Test-Path -LiteralPath $StateFile) {
    $saved = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
    foreach ($p in $saved.results.PSObject.Properties) { $State.results[$p.Name] = $p.Value }
    foreach ($p in $saved.attempts.PSObject.Properties) { $State.attempts[$p.Name] = $p.Value }
    $State.restarts = $saved.restarts
}
function Save-State {
    $tmp = "$StateFile.tmp"
    $State | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $StateFile -Force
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
        Where-Object { $_.enabled -ne $false })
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
if ($features.Count) {
    [void]$Steps.Add((New-Step 'features' 'Finish' 'Windows features (Sandbox, Linux)' (PsFile $w11 "-CLI -Silent -Config `"$featureCfg`"") 30 $null))
}

# ---------- window ----------
$Form = New-Object Windows.Forms.Form
$Form.Text = 'Setting up Windows'
$Form.BackColor = [Drawing.Color]::FromArgb(24, 24, 28)
$Form.ForeColor = [Drawing.Color]::White
$Form.Font = New-Object Drawing.Font('Segoe UI', 11)
$Form.Padding = New-Object Windows.Forms.Padding(40)
if ($DryRun) {
    $Form.Size = New-Object Drawing.Size(1000, 640); $Form.StartPosition = 'CenterScreen'
    $Form.Text += ' (dry run - nothing is changed)'
} else {
    $Form.FormBorderStyle = 'None'; $Form.StartPosition = 'Manual'; $Form.TopMost = $true
    $Form.Bounds = [Windows.Forms.SystemInformation]::VirtualScreen
}
$List = New-Object Windows.Forms.ListView
$List.Dock = 'Fill'; $List.View = 'Details'; $List.FullRowSelect = $true
$List.BackColor = $Form.BackColor; $List.ForeColor = $Form.ForeColor
foreach ($c in @(@('Stage', 110), @('Item', 260), @('Result', 110), @('Details', 420))) { [void]$List.Columns.Add($c[0], $c[1]) }
$List.Add_SizeChanged({ $List.Columns[3].Width = [Math]::Max(420, $List.ClientSize.Width - 480) })
$List.ShowItemToolTips = $true
$Title = New-Object Windows.Forms.Label
$Title.Dock = 'Top'; $Title.Height = 48; $Title.Font = New-Object Drawing.Font('Segoe UI', 18)
$Status = New-Object Windows.Forms.Label
$Status.Dock = 'Top'; $Status.Height = 30
$Bar = New-Object Windows.Forms.ProgressBar
$Bar.Dock = 'Top'; $Bar.Height = 14; $Bar.Maximum = [Math]::Max($Steps.Count, 1)
$Buttons = New-Object Windows.Forms.FlowLayoutPanel
$Buttons.Dock = 'Bottom'; $Buttons.Height = 48; $Buttons.FlowDirection = 'RightToLeft'
function New-Button($Text) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $Text; $b.AutoSize = $true; $b.Visible = $false; $b.ForeColor = [Drawing.Color]::Black
    $b.BackColor = [Drawing.Color]::Gainsboro
    $Buttons.Controls.Add($b); $b
}
$BtnClose = New-Button 'Close'
$BtnContinue = New-Button 'Continue without restore point'
$BtnRetry = New-Button 'Retry'
$Form.Controls.AddRange(@($List, $Buttons, $Bar, $Status, $Title))
$Title.Text = 'Setting up Windows. Please do not turn off the PC.'

$Rows = @{}
foreach ($s in $Steps) {
    $row = New-Object Windows.Forms.ListViewItem($s.Stage)
    [void]$row.SubItems.Add($s.Name); [void]$row.SubItems.Add('Waiting'); [void]$row.SubItems.Add('')
    [void]$List.Items.Add($row); $Rows[$s.Id] = $row
}
function Show-Result($Id, $Result, $Detail) {
    $row = $Rows[$Id]; if (-not $row) { return }
    $row.SubItems[2].Text = $Result; $row.SubItems[3].Text = "$Detail"; $row.UseItemStyleForSubItems = $true
    $row.ForeColor = switch ($Result) {
        'Done' { [Drawing.Color]::LightGreen } 'Failed' { [Drawing.Color]::Salmon }
        'Partly' { [Drawing.Color]::Khaki } 'Skipped' { [Drawing.Color]::Gray }
        default { [Drawing.Color]::White } }
    $row.EnsureVisible()
}
function Set-Result($Id, $Result, $Detail) {
    $State.results[$Id] = @{ result = $Result; detail = "$Detail" }
    Save-State; Show-Result $Id $Result $Detail
    Write-Log "$Id : $Result $Detail"
    $Bar.Value = [Math]::Min(@($Steps | Where-Object { $State.results.ContainsKey($_.Id) }).Count, $Bar.Maximum)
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
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    Register-ScheduledTask -TaskName $TaskName -Force `
        -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`"") `
        -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $user) `
        -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 4 -ExecutionTimeLimit ([TimeSpan]::Zero)) | Out-Null
}
function Unregister-Resume {
    if ($DryRun) { return }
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
          waitStart = Get-Date; lastPoll = [DateTime]::MinValue; lastBeat = [DateTime]::MinValue; canClose = $false }

function Stop-Child {
    if ($Run.proc -and -not $Run.proc.HasExited) { & taskkill.exe /PID $Run.proc.Id /T /F 2>&1 | Out-Null }
    $Run.proc = $null
}
function Complete-Run([string]$Message) {
    $Run.phase = 'finished'; $Run.canClose = $true
    Unregister-Resume; Disable-Lock
    if (-not $DryRun) {
        $wingetLogs = "$env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir"
        Copy-Item -LiteralPath $wingetLogs -Destination "$LogDir\winget" -Recurse -Force -ErrorAction SilentlyContinue
    }
    $all = @($State.results.Values)
    $Title.Text = $Message
    $Status.Text = 'Done: {0}   Partly: {1}   Failed: {2}   Skipped: {3}      Logs: {4}' -f `
        @($all | Where-Object result -eq 'Done').Count, @($all | Where-Object result -eq 'Partly').Count,
        @($all | Where-Object result -eq 'Failed').Count, @($all | Where-Object result -eq 'Skipped').Count, $LogDir
    $BtnRetry.Visible = $false; $BtnContinue.Visible = $false; $BtnClose.Visible = $true
    Write-Log $Message
}
function Restart-ForStep {
    $Run.phase = 'restarting'; $Run.canClose = $true
    $State.restarts++; Save-State
    $Status.Text = 'Restarting to finish changes. Setup continues after you sign in.'
    Write-Log 'Restarting'
    Disable-Lock
    if ($DryRun) { $Form.Close(); return }
    & shutdown.exe /r /t 10 /c 'Setup will continue after restart.' | Out-Null
}
function Start-Step($s) {
    $State.attempts[$s.Id] = 1 + [int]$State.attempts[$s.Id]; Save-State
    Show-Result $s.Id 'Running' ''
    $Status.Text = "$($s.Stage): $($s.Name)"
    $safe = $s.Id -replace '[^\w.-]', '_'
    $exe = $s.Exe; $arguments = $s.Args
    if ($DryRun) { $exe = 'powershell.exe'; $arguments = '-NoProfile -Command "Start-Sleep -Milliseconds 400; ''dry run''"' }
    $empty = Join-Path $LogDir 'stdin.empty'
    if (-not (Test-Path $empty)) { New-Item -ItemType File -Path $empty | Out-Null }
    $p = Start-Process -FilePath $exe -ArgumentList $arguments -PassThru -WindowStyle Hidden `
        -RedirectStandardInput $empty -RedirectStandardOutput "$LogDir\$safe.out.log" -RedirectStandardError "$LogDir\$safe.err.log"
    $null = $p.Handle   # keeps ExitCode readable
    $Run.proc = $p; $Run.step = $s; $Run.started = Get-Date
}
function Complete-Step {
    $s = $Run.step; $code = $Run.proc.ExitCode; $Run.proc = $null
    $safe = $s.Id -replace '[^\w.-]', '_'
    $last = Get-Content "$LogDir\$safe.out.log", "$LogDir\$safe.err.log" -ErrorAction SilentlyContinue |
        Where-Object { $_.Trim() -and $_ -notmatch 'Transcript (started|stopped)|^\*+$' } | Select-Object -Last 1
    switch ($code) {
        0 { Set-Result $s.Id 'Done' $last }
        2 { Set-Result $s.Id 'Partly' $last }
        { $_ -in 3010, 1641 } { $Run.reboot = $true; Set-Result $s.Id 'Done' 'Needs restart' }
        default {
            if ($s.Id -eq 'restore') {
                Show-Result $s.Id 'Failed' $last
                $Run.phase = 'blocked'; $Status.Text = "Restore point failed: $last"
                $BtnRetry.Visible = $true; $BtnContinue.Visible = $true; $BtnClose.Visible = $true
            } else { Set-Result $s.Id 'Failed' "Exit code $code. $last" }
        }
    }
    if ($FakeRestart -and $DryRun -and $s.Id -eq 'checkapps' -and $State.restarts -eq 0) { $Run.reboot = $true }
}
function Test-SchneegansBusy {
    if ($DryRun) { return $false }
    [bool](Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object {
        $_.ProcessId -ne $PID -and $_.CommandLine -match 'Setup\\Scripts\\(FirstLogon|UserOnce)\.ps1' })
}

function Show-Progress {
    $s = $Run.step
    $safe = $s.Id -replace '[^\w.-]', '_'
    $line = Get-Content -LiteralPath "$LogDir\$safe.out.log" -Tail 5 -ErrorAction SilentlyContinue |
        Where-Object { $_.Trim() -and $_ -notmatch 'Transcript (started|stopped)|^\*+$' } | Select-Object -Last 1
    $ran = (Get-Date) - $Run.started
    $Status.Text = '{0}: {1}   ({2}:{3:00})' -f $s.Stage, $s.Name, [int][Math]::Floor($ran.TotalMinutes), $ran.Seconds
    if ($line -and $Rows[$s.Id]) { $Rows[$s.Id].SubItems[3].Text = $line.Trim() }
}
function Invoke-Tick {
    # tells Cover.ps1 that Ultra is on screen and alive
    if (-not $DryRun -and ((Get-Date) - $Run.lastBeat).TotalSeconds -ge 2) {
        $Run.lastBeat = Get-Date
        Set-Content -LiteralPath "$Root\alive" -Value '' -ErrorAction SilentlyContinue
    }
    if (-not $DryRun -and $Run.phase -in 'wait', 'run', 'blocked') {
        if ([UltraLock]::UnlockRequested) {
            Stop-Child; Complete-Run 'Stopped with the unlock keys. Some steps did not run.'; return
        }
        if ($Settings.lockScreen) { [UltraLock]::Taskbar($false); [UltraLock]::Front($Form.Handle) }
    }
    switch ($Run.phase) {
        'wait' {
            if (((Get-Date) - $Run.lastPoll).TotalSeconds -lt $(if ($DryRun) { 0 } else { 5 })) { return }
            $Run.lastPoll = Get-Date
            $Status.Text = 'Waiting for Windows sign-in scripts to finish...'
            if (Test-SchneegansBusy) { $Run.quiet = 0 } else { $Run.quiet++ }
            $late = ((Get-Date) - $Run.waitStart).TotalMinutes -gt $Settings.waitForSetupScriptsMinutes
            if ($Run.quiet -ge 3 -or $late) { Enable-Shell; $Run.phase = 'run' }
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

$BtnRetry.Add_Click({
    $State.attempts['restore'] = 0; $BtnRetry.Visible = $false; $BtnContinue.Visible = $false; $BtnClose.Visible = $false
    $Run.phase = 'run'
})
$BtnContinue.Add_Click({
    Set-Result 'restore' 'Skipped' 'Continued without a restore point'
    $BtnRetry.Visible = $false; $BtnContinue.Visible = $false; $BtnClose.Visible = $false
    $Run.phase = 'run'
})
$BtnClose.Add_Click({
    if ($Run.phase -eq 'blocked') { Unregister-Resume }
    $Run.canClose = $true; $Form.Close()
})
$Form.Add_FormClosing({ param($sender, $e) if (-not $Run.canClose -and -not $DryRun) { $e.Cancel = $true } })

$Timer = New-Object Windows.Forms.Timer
$Timer.Interval = 500
$Timer.Add_Tick({
    try {
        Invoke-Tick
        if ($Run.phase -eq 'finished' -and $DryRun -and $Snapshot) {
            $bmp = New-Object Drawing.Bitmap($Form.Width, $Form.Height)
            $Form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $Form.Width, $Form.Height)))
            $bmp.Save($Snapshot); $bmp.Dispose()
        }
        if ($Run.phase -eq 'finished' -and $DryRun -and $AutoClose) { $Form.Close() }
    } catch {
        Write-Log "ERROR: $_ $($_.ScriptStackTrace)"
        $Timer.Stop(); Stop-Child
        Complete-Run "Setup stopped because of an error: $($_.Exception.Message)"
    }
})

try {
    foreach ($s in $Steps) {
        if ($State.results.ContainsKey($s.Id)) { Show-Result $s.Id $State.results[$s.Id].result $State.results[$s.Id].detail }
    }
    Register-Resume
    if ($State.results.Count) { Enable-Shell; $Run.phase = 'run' }
    $Form.Add_Shown({ Enable-Lock; $Form.Activate(); $Timer.Start() })
    [Windows.Forms.Application]::Run($Form)
} finally {
    $Timer.Stop()
    Disable-Lock
    $mutex.Dispose()
}
