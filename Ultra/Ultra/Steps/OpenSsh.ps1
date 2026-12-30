# OpenSSH server: installed from Windows' own optional features, started now and at every boot.
$ErrorActionPreference = 'Stop'
trap { "OpenSSH server: $($_.Exception.Message)"; exit 1 }
$capability = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
if (-not $capability) { 'OpenSSH server is not offered by this Windows'; exit 1 }
if ($capability.State -ne 'Installed') {
    'Downloading and installing from Windows Update...'
    Add-WindowsCapability -Online -Name $capability.Name | Out-Null
}
Set-Service -Name sshd -StartupType Automatic
Start-Service -Name sshd
# Windows adds this rule with the feature; only made here if it did not
if (-not (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Direction Inbound `
        -Protocol TCP -LocalPort 22 -Action Allow -Profile Private | Out-Null
}
$rule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP'
"OpenSSH server is running and starts with Windows (firewall rule for: $($rule.Profile) networks)"
exit 0
