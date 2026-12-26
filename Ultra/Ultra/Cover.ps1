param(
    [switch]$AsShell,       # standing in for Explorer after a restart, until Ultra hands the desktop back
    [string]$Heartbeat,   # Ultra touches this while it runs; default: next to this script
    [string]$ShellKey = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon',
    [string]$Explorer = 'explorer.exe',
    [int]$TimeoutSeconds = 0,
    [switch]$Test           # testing: invisible window
)
# A black screen, so the desktop is not used before setup is ready.
#   without -AsShell: covers the first sign-in until Ultra's window is up
#   with -AsShell:    is the whole desktop; if Ultra does not show up or stops, Explorer comes back
$ErrorActionPreference = 'Stop'
if (-not $Heartbeat) { $Heartbeat = Join-Path $PSScriptRoot 'alive' }
if (-not $TimeoutSeconds) { $TimeoutSeconds = if ($AsShell) { 120 } else { 300 } }
$started = Get-Date

function Restore-Desktop {
    Remove-ItemProperty -Path $ShellKey -Name Shell -ErrorAction SilentlyContinue
    Start-Process $Explorer
}
function Get-LastBeat {
    if (Test-Path -LiteralPath $Heartbeat) { (Get-Item -LiteralPath $Heartbeat).LastWriteTime } else { [DateTime]::MinValue }
}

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
                $handedBack = -not (Get-ItemProperty -Path $ShellKey -Name Shell -ErrorAction SilentlyContinue)
                $last = if ($beat -gt $started) { $beat } else { $started }
                if ($handedBack -or ((Get-Date) - $last).TotalSeconds -gt $TimeoutSeconds) {
                    $timer.Stop(); Restore-Desktop; $form.Close()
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
