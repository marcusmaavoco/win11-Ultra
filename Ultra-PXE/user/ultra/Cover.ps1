param(
    [switch]$AsShell,       # standing in for Explorer after a restart, until Ultra hands the desktop back
    [string]$Heartbeat,   # Ultra touches this while it runs; default: next to this script
    [string]$ShellKey = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon',
    [string]$Explorer = 'explorer.exe',
    [int]$TimeoutSeconds = 0,
    [string]$TaskName = 'UltraResume',
    [int]$NudgeSeconds = 20,
    [string]$DesktopProcess = 'explorer',
    [int]$SwapSeconds = 8,    # how long the shell setting is lifted while Explorer starts
    [switch]$Test           # testing: invisible window
)
# A black screen, so the desktop is not used before setup is ready.
#   without -AsShell: covers the first sign-in until Ultra's window is up
#   with -AsShell:    takes Explorer's place at sign-in, so Ultra is first; once Ultra is up the desktop is
#                     started behind it (some installers need it). If Ultra does not show up, Explorer comes back
$ErrorActionPreference = 'Stop'
if (-not $Heartbeat) { $Heartbeat = Join-Path $PSScriptRoot 'alive' }
if (-not $TimeoutSeconds) { $TimeoutSeconds = if ($AsShell) { 120 } else { 300 } }
$started = Get-Date

function Test-Desktop {
    $session = (Get-Process -Id $PID).SessionId
    [bool](Get-Process -Name $DesktopProcess -ErrorAction SilentlyContinue | Where-Object SessionId -eq $session)
}
function Restore-Desktop {
    # RustyFiles may have been put here by setup: only a setting of our own is removed
    $value = (Get-ItemProperty -Path $ShellKey -Name Shell -ErrorAction SilentlyContinue).Shell
    if ($value -notmatch 'rustyfiles') { Remove-ItemProperty -Path $ShellKey -Name Shell -ErrorAction SilentlyContinue }
    if (-not (Test-Desktop)) { Start-Process $Explorer }
}
$swap = @{ value = $null; until = [DateTime]::MinValue; last = [DateTime]::MinValue }
# Explorer only draws a desktop when it is the configured shell, so the setting is lifted while it starts.
# This runs without administrator rights, as the desktop must.
function Start-DesktopBehind {
    $value = (Get-ItemProperty -Path $ShellKey -Name Shell -ErrorAction SilentlyContinue).Shell
    if (-not $value) { return }
    $swap.value = $value; $swap.last = Get-Date; $swap.until = (Get-Date).AddSeconds($SwapSeconds)
    Remove-ItemProperty -Path $ShellKey -Name Shell
    Start-Process $Explorer
}
# puts the setting back, unless setup finished in the meantime
function Complete-Swap {
    if (-not (Test-Path -LiteralPath (Join-Path (Split-Path $Heartbeat) 'done'))) {
        Set-ItemProperty -Path $ShellKey -Name Shell -Value $swap.value
    }
    $swap.value = $null
}
function Get-LastBeat {
    if (Test-Path -LiteralPath $Heartbeat) { (Get-Item -LiteralPath $Heartbeat).LastWriteTime } else { [DateTime]::MinValue }
}

# the logon task should have started Ultra by now; if it has not, start it from here
function Start-Ultra {
    & schtasks.exe /run /tn $TaskName 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0 -or $Test) { return }
    # the task is gone (power lost while it was being saved): Windows asks to allow it
    $script = Join-Path $PSScriptRoot 'Ultra.ps1'
    try { Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`"" } catch { }
}
$nudged = $false

try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $form = New-Object Windows.Forms.Form
    $form.FormBorderStyle = 'None'; $form.StartPosition = 'Manual'; $form.BackColor = [Drawing.Color]::Black
    $form.Bounds = [Windows.Forms.SystemInformation]::VirtualScreen
    $form.ShowInTaskbar = $false
    $form.TopMost = -not $AsShell      # as the shell it stays behind Ultra's window
    if ($Test) { $form.Opacity = 0; $form.TopMost = $false }
    $label = New-Object Windows.Forms.Label
    $label.Dock = 'Fill'; $label.TextAlign = 'MiddleCenter'; $label.ForeColor = [Drawing.Color]::White
    $label.Font = New-Object Drawing.Font('Segoe UI', 18); $label.Text = 'Setting up Windows...'
    $form.Controls.Add($label)

    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 500
    $timer.Add_Tick({
        try {
            $beat = Get-LastBeat
            if ($AsShell) {
                if ($swap.value) {
                    if ((Get-Date) -ge $swap.until) { Complete-Swap }
                    return
                }
                # setup left the desktop to you: start it if needed and get out of sight. The shell setting stays, so
                # a power cut still comes back to setup first
                $released = Join-Path (Split-Path $Heartbeat) 'released'
                if ((Test-Path -LiteralPath $released) -and (Get-Item -LiteralPath $released).LastWriteTime -gt $started) {
                    if (Test-Desktop) {
                        if ($form.Visible) { $form.Hide() }
                        if (Test-Path -LiteralPath (Join-Path (Split-Path $Heartbeat) 'done')) { $timer.Stop(); $form.Close() }
                    }
                    elseif (((Get-Date) - $swap.last).TotalSeconds -gt 15) { Start-DesktopBehind }
                    return
                }
                $handedBack = -not (Get-ItemProperty -Path $ShellKey -Name Shell -ErrorAction SilentlyContinue)
                if (-not $script:nudged -and $beat -le $started -and ((Get-Date) - $started).TotalSeconds -gt $NudgeSeconds) {
                    $script:nudged = $true; Start-Ultra
                }
                $last = if ($beat -gt $started) { $beat } else { $started }
                # setup already finished: another account that still carries the setting
                $finished = Test-Path -LiteralPath (Join-Path (Split-Path $Heartbeat) 'done')
                if ($handedBack -or $finished -or ((Get-Date) - $last).TotalSeconds -gt $TimeoutSeconds) {
                    $timer.Stop(); Restore-Desktop; $form.Close()
                } elseif ($beat -gt $started -and ((Get-Date) - $swap.last).TotalSeconds -gt 15 -and -not (Test-Desktop)) {
                    Start-DesktopBehind
                }
            } elseif ($beat -gt $started -or ((Get-Date) - $started).TotalSeconds -gt $TimeoutSeconds) {
                $timer.Stop(); $form.Close()
            }
        } catch { $timer.Stop(); if ($AsShell) { Restore-Desktop }; $form.Close() }
    })
    $form.Add_Shown({ $timer.Start() })
    [Windows.Forms.Application]::Run($form)
} catch {
    # never leave someone with a black screen and no desktop
    if ($AsShell) { Restore-Desktop }
}
