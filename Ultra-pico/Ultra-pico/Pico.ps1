#Requires -Version 5.1
<#
  Ultra-pico: Ultra's setup screen over a short list of steps. Apps are already copied during Windows
  setup; here Windows is debloated hard and cleaned up. Nothing is downloaded, no restore point, no restart.
  -DryRun shows the window and changes nothing on the PC. -Step runs one step (used by the window itself).
#>
param(
    [switch]$DryRun,
    [string]$Step,
    [string]$Since,             # for the cleanup step
    [string]$Snapshot           # DryRun only: save a picture of the window
)
$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$Work = if ($DryRun) { Join-Path $env:TEMP 'ultra-pico-dryrun' } else { "$env:SystemDrive\tmp\UltraPico" }
$LogFile = Join-Path $Work 'pico.log'
$DesktopList = Join-Path $Work 'desktop-before.txt'

# ---------- one step, in its own process ----------
if ($Step) {
    $config = Get-Content -LiteralPath "$Root\Debloat\Win11Debloat-Config.json" -Raw | ConvertFrom-Json
    $w11 = "$Work\Win11Debloat\Win11Debloat.ps1"
    function Invoke-Debloat([string]$File, [string[]]$Extra) {
        $ErrorActionPreference = 'Continue'    # its exit code decides, not what it writes to stderr
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $w11 -CLI -Silent -Config $File @Extra 2>&1 | ForEach-Object { "$_" }
        exit $LASTEXITCODE
    }
    switch ($Step) {
        'debloat' {
            # Win11Debloat writes next to itself, the media is read-only
            Copy-Item -LiteralPath "$Root\Debloat\Win11Debloat" -Destination $Work -Recurse -Force
            Get-ChildItem -LiteralPath "$Work\Win11Debloat" -Recurse -File | ForEach-Object { $_.IsReadOnly = $false }
            $config | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$Work\config.json" -Encoding UTF8
            Invoke-Debloat "$Work\config.json"
        }
        'debloat-new' {
            $new = [ordered]@{ Version = $config.Version; Tweaks = $config.Tweaks; Deployment = $config.Deployment }
            $new | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$Work\config-new-users.json" -Encoding UTF8
            Invoke-Debloat "$Work\config-new-users.json" '-Sysprep'
        }
        'services' {
            foreach ($name in 'DiagTrack', 'dmwappushservice', 'MapsBroker', 'RetailDemo', 'Fax', 'WerSvc') {
                $service = Get-Service -Name $name -ErrorAction SilentlyContinue
                if (-not $service) { continue }
                Stop-Service -InputObject $service -Force -ErrorAction SilentlyContinue
                Set-Service -InputObject $service -StartupType Disabled -ErrorAction SilentlyContinue
                "Turned off: $($service.DisplayName)"
            }
            foreach ($path in '\Microsoft\Windows\Application Experience\', '\Microsoft\Windows\Customer Experience Improvement Program\',
                              '\Microsoft\Windows\Feedback\Siuf\') {
                Get-ScheduledTask -TaskPath $path -ErrorAction SilentlyContinue | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null
            }
            'Telemetry and unused services are off'
        }
        'disk' {
            $ErrorActionPreference = 'Continue'
            & powercfg.exe /hibernate off
            & dism.exe /Online /Set-ReservedStorageState /State:Disabled 2>&1 | ForEach-Object { "$_" }
            Remove-Item -Path "$env:TEMP\*", "$env:SystemRoot\Temp\*" -Recurse -Force -ErrorAction SilentlyContinue
            'Hibernation and reserved storage are off, temporary files removed'
        }
        default { "Unknown step $Step"; exit 1 }
    }
    exit 0
}

# ---------- the window ----------
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, WindowsBase
New-Item -ItemType Directory -Path $Work -Force | Out-Null
function Write-Log([string]$Text) { Add-Content -LiteralPath $LogFile -Value ('{0:u} {1}' -f (Get-Date), $Text) -Encoding UTF8 }
$created = $false
$mutex = New-Object Threading.Mutex($true, $(if ($DryRun) { 'UltraPicoDryRun' } else { 'Global\UltraPico' }), [ref]$created)
if (-not $created) { exit 0 }
. "$Root\Lock.ps1"
. "$Root\Window.ps1"

function New-Step($Id, $Stage, $Name, $Script, $Arguments, $Minutes) {
    [pscustomobject]@{ Id = $Id; Stage = $Stage; Name = $Name; Script = $Script; Args = $Arguments; Minutes = $Minutes }
}
$config = Get-Content -LiteralPath "$Root\Debloat\Win11Debloat-Config.json" -Raw | ConvertFrom-Json
$Debloat = 'Debloat and essentials'
$Defaults = 'Settings and defaults'
$Steps = @(
    New-Step 'debloat' $Debloat "Removing $($config.Apps.Count) apps, applying $($config.Tweaks.Count) settings" "$Root\Pico.ps1" '-Step debloat' 45
    New-Step 'debloat-new' $Debloat 'Same settings for new users' "$Root\Pico.ps1" '-Step debloat-new' 45
    New-Step 'apps' 'Apps' 'Chrome and updater, MobaXterm, OpenSSH, Remote Desktop, power' "$Root\Steps\CopyApps.ps1" '' 20
    New-Step 'services' $Defaults 'Telemetry and unused services' "$Root\Pico.ps1" '-Step services' 10
    New-Step 'disk' $Defaults 'Freeing disk space' "$Root\Pico.ps1" '-Step disk' 15
    New-Step 'cleanup' $Defaults 'Startup apps, desktop shortcuts, taskbar' "$Root\Steps\Cleanup.ps1" '' 10
)
$Rows = @{}
foreach ($s in $Steps) { $Rows[$s.Id] = @{ name = $s.Name; result = 'Waiting'; detail = '' } }
$State = @{ started = [DateTime]::UtcNow.Ticks }
$View = @{ title = 'Please do not turn off the PC'; status = '' }
$Run = @{ proc = $null; step = $null; started = $null; canClose = $false; since = 0; shot = $false }

function Lock-Screen { if (-not $DryRun) { [UltraLock]::On(); [void][UltraLock]::SetThreadExecutionState([uint32]2147483651) } }
function Unlock-Screen {
    if ($DryRun) { return }
    [UltraLock]::Off(); [UltraLock]::Taskbar($true)
    [void][UltraLock]::SetThreadExecutionState([uint32]2147483648)
}
function Complete-Run([string]$Message) {
    $Timer.Stop()
    $failed = @($Steps | Where-Object { $Rows[$_.Id].result -in 'Failed', 'Partly' } | ForEach-Object Name)
    Write-Log "$Message Failed: $(if ($failed) { $failed -join ', ' } else { 'none' }). Total time $(Get-Elapsed)"
    # Start menu and taskbar read their settings when they start
    if (-not $DryRun) { Get-Process explorer, StartMenuExperienceHost -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
    Unlock-Screen
    Close-Ui
}
function Start-Step($s) {
    $Rows[$s.Id].result = 'Running'; $View.stage = $s.Stage; $View.status = ''; Update-Window
    Write-Log "==== $($s.Name)"
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$($s.Script)`" $($s.Args)"
    if ($s.Id -eq 'cleanup') { $arguments += " -Since $($Run.since) -KeepList `"$DesktopList`"" }
    if ($DryRun) { $arguments = "-NoProfile -Command `"'Preview: $($s.Name)'; Start-Sleep -Milliseconds 1200`"" }
    $Run.proc = Start-Process powershell.exe -ArgumentList $arguments -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput "$Work\step.out" -RedirectStandardError "$Work\step.err"
    $null = $Run.proc.Handle
    $Run.step = $s; $Run.started = Get-Date
}
function Get-Lines([string]$Path) {
    @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue | Where-Object { $_.Trim() -and $_ -notmatch 'Transcript (started|stopped)|^\*+\s*$' })
}
function Complete-Step($Result) {
    $s = $Run.step; $lines = @(Get-Lines "$Work\step.out")
    $errors = @(Get-Lines "$Work\step.err")
    foreach ($line in $lines + $errors) { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 }
    $Rows[$s.Id].result = $Result
    $Rows[$s.Id].detail = if ($lines) { $lines[-1].Trim() } elseif ($errors) { $errors[-1].Trim() } else { '' }
    Write-Log "$($s.Id): $Result"
    Remove-Item -LiteralPath "$Work\step.out", "$Work\step.err" -Force -ErrorAction SilentlyContinue
    $Run.proc = $null; Update-Window
}
function Invoke-Tick {
    Set-Content -LiteralPath "$Work\alive" -Value '' -ErrorAction SilentlyContinue    # the black cover closes
    if (-not $DryRun) {
        if ([UltraLock]::UnlockRequested) {
            if ($Run.proc -and -not $Run.proc.HasExited) { & taskkill.exe /PID $Run.proc.Id /T /F 2>&1 | Out-Null }
            Complete-Run 'Stopped with Ctrl+Shift+Alt+U.'; return
        }
        [UltraLock]::Taskbar($false); [UltraLock]::Front((Get-WindowHandle))
    }
    if ($Run.proc) {
        if ($Run.proc.HasExited) {
            Complete-Step $(switch ($Run.proc.ExitCode) { 0 { 'Done' } 2 { 'Partly' } default { 'Failed' } })
        } elseif (((Get-Date) - $Run.started).TotalMinutes -gt $Run.step.Minutes) {
            & taskkill.exe /PID $Run.proc.Id /T /F 2>&1 | Out-Null
            Complete-Step 'Failed'
        } else {
            $last = Get-Lines "$Work\step.out" | Select-Object -Last 1
            if ($last) { $Rows[$Run.step.Id].detail = $last.Trim() }
            Update-Window
            if ($DryRun -and $Snapshot -and -not $Run.shot -and $Run.step.Id -eq 'apps' -and $last) { Save-Picture $Snapshot; $Run.shot = $true }
        }
        return
    }
    $next = $Steps | Where-Object { $Rows[$_.Id].result -eq 'Waiting' } | Select-Object -First 1
    if ($next) { Start-Step $next } else { Complete-Run 'Setup finished.' }
}

if (-not $DryRun) {
    $folders = [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory')
    Set-Content -LiteralPath $DesktopList -Encoding UTF8 -Value @(
        Get-ChildItem -LiteralPath $folders -File -Force -ErrorAction SilentlyContinue | ForEach-Object FullName)
}
$Run.since = (Get-Date).Ticks
$Timer = New-Object Windows.Threading.DispatcherTimer
$Timer.Interval = [TimeSpan]::FromMilliseconds(500)
$Timer.Add_Tick({
    try { Invoke-Tick } catch { Write-Log "ERROR: $_ $($_.ScriptStackTrace)"; Complete-Run "Setup stopped because of an error: $($_.Exception.Message)" }
})
try {
    Write-Log 'Ultra-pico started'
    $View.stage = $Debloat
    Open-Window $true
    Lock-Screen
    $Timer.Start()
    [Windows.Threading.Dispatcher]::Run()
} finally {
    Unlock-Screen
    $mutex.Dispose()
}
