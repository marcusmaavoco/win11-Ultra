# OpenSSH server from Microsoft's own installer (PowerShell/Win32-OpenSSH), not from Windows optional
# features: those come from Windows Update, which can take very long. A copy in Apps\Installers is used;
# without one it is downloaded from GitHub. Started now and at every boot.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
trap { "OpenSSH server: $($_.Exception.Message)"; exit 1 }
$pattern = '^OpenSSH-Win64-.*\.msi$'

if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
    $folder = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\Apps\Installers'))   # msiexec cannot open ".."
    $msi = (Get-ChildItem -LiteralPath $folder -File -ErrorAction SilentlyContinue | Where-Object Name -match $pattern |
        Sort-Object Name | Select-Object -Last 1).FullName
    if (-not $msi) {
        'Downloading OpenSSH from GitHub...'
        [Net.ServicePointManager]::SecurityProtocol = 'Tls12'
        $release = Invoke-RestMethod 'https://api.github.com/repos/PowerShell/Win32-OpenSSH/releases/latest' -TimeoutSec 60
        $asset = $release.assets | Where-Object name -match $pattern | Select-Object -First 1
        if (-not $asset) { throw 'the latest GitHub release has no 64-bit installer' }
        $msi = Join-Path $env:TEMP $asset.name
        Invoke-WebRequest $asset.browser_download_url -OutFile $msi -UseBasicParsing -TimeoutSec 300
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $msi
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw "$(Split-Path $msi -Leaf) is not signed by Microsoft"
    }
    "Installing $(Split-Path $msi -Leaf)..."
    $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart ADDLOCAL=Server" -Wait -PassThru
    if ($p.ExitCode -notin 0, 3010) { throw "installer exit code $($p.ExitCode)" }
}
Set-Service -Name sshd -StartupType Automatic
Start-Service -Name sshd
# the installer adds a firewall rule; one is only made here if there is none
$rules = @(Get-NetFirewallRule -Direction Inbound -Enabled True -Action Allow -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match 'OpenSSH|sshd' -or $_.DisplayName -match 'OpenSSH' })
if (-not $rules) {
    $rules = @(New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Direction Inbound `
        -Protocol TCP -LocalPort 22 -Action Allow -Profile Private)
}
"OpenSSH server is running and starts with Windows (firewall rule for: $(($rules.Profile | Select-Object -Unique) -join ', ') networks)"
exit 0
