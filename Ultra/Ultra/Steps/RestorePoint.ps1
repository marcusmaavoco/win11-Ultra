param([string]$BackupRoot = 'C:\ProgramData\Ultra\RegistryBackup',
    [switch]$BackupOnly)                       # testing: no restore point
# Before anything is changed: a registry backup, then a System Restore point.
$ErrorActionPreference = 'Stop'

function Backup-Registry {
    $dir = Join-Path $BackupRoot (Get-Date -Format 'yyyy-MM-dd_HHmmss')
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    # the registry can hold passwords: administrators and Windows only
    & icacls.exe $BackupRoot /inheritance:r /grant '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'could not protect the registry backup folder' }

    foreach ($hive in @(@('HKLM\SOFTWARE', 'SOFTWARE'), @('HKLM\SYSTEM', 'SYSTEM'), @('HKCU', 'CurrentUser'))) {
        & reg.exe save $hive[0] "$dir\$($hive[1]).hiv" /y | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "registry backup of $($hive[0]) failed" }
    }
    # the profile new users are copied from
    Copy-Item -LiteralPath "$env:SystemDrive\Users\Default\NTUSER.DAT" -Destination "$dir\DefaultUser.hiv" -Force
    @(
        'Registry backup made by Ultra before setup.'
        'Easiest way back: System Restore, point "Before Ultra setup".'
        'By hand, in an administrator prompt, then restart:'
        '  reg restore HKCU CurrentUser.hiv'
        'SOFTWARE and SYSTEM are in use while Windows runs: from Windows recovery, copy'
        'SOFTWARE.hiv and SYSTEM.hiv over C:\Windows\System32\config\SOFTWARE and SYSTEM.'
    ) | Set-Content -LiteralPath "$dir\README.txt" -Encoding UTF8
    $dir
}

try {
    $backup = Backup-Registry
    if ($BackupOnly) { "Registry backup in $backup"; exit 0 }

    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    $name = 'SystemRestorePointCreationFrequency'
    Enable-ComputerRestore -Drive "$env:SystemDrive\"
    $old = (Get-ItemProperty -Path $key -Name $name -ErrorAction SilentlyContinue).$name
    Set-ItemProperty -Path $key -Name $name -Value 0 -Type DWord   # lift the once-per-24h limit
    try {
        Checkpoint-Computer -Description 'Before Ultra setup' -RestorePointType MODIFY_SETTINGS
    } finally {
        if ($null -eq $old) { Remove-ItemProperty -Path $key -Name $name }
        else { Set-ItemProperty -Path $key -Name $name -Value $old }
    }
    if (-not (Get-ComputerRestorePoint | Where-Object Description -eq 'Before Ultra setup')) {
        throw 'The restore point was not found after creating it.'
    }
    "Restore point created, registry backup in $backup"
    exit 0
} catch {
    "$($_.Exception.Message)"
    exit 1
}
