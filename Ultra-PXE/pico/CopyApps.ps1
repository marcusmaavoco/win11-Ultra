# Puts the apps on the PC by copying their files (no installers), and turns on OpenSSH, Remote Desktop
# and maximum performance. Run during Windows setup by the system script; Pico.ps1 runs it again at first
# sign-in, where it only does what is still missing. -Preview changes nothing.
param([switch]$Preview)
$ErrorActionPreference = 'Stop'
$files = Join-Path (Split-Path $PSScriptRoot) 'Files'
$programs = $env:ProgramFiles
$menu = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs"
$script:bad = 0

function Part([string]$Name, [scriptblock]$Do) {
    if ($Preview) { "would do: $Name"; return }
    try { & $Do; "OK    $Name" } catch { $script:bad++; "FAIL  ${Name}: $($_.Exception.Message)" }
}
function Copy-App([string]$Source, [string]$Target, [string]$Check) {
    if (Test-Path -LiteralPath (Join-Path $Target $Check)) { return }
    if (-not (Test-Path -LiteralPath (Join-Path $files "$Source\$Check"))) { throw "$Source\$Check is not on the media" }
    New-Item -ItemType Directory -Path $Target -Force | Out-Null
    Copy-Item -Path "$files\$Source\*" -Destination $Target -Recurse -Force
    # media files are often read-only
    Get-ChildItem -LiteralPath $Target -Recurse -File | ForEach-Object { $_.IsReadOnly = $false }
}
# Over iVentoy there are no app files next to this script: they are downloaded from their makers instead
function Get-Signed([string]$Url, [string]$Name, [string]$Publisher) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    $path = Join-Path $env:TEMP $Name
    Invoke-WebRequest $Url -OutFile $path -UseBasicParsing -TimeoutSec 600
    if ($Publisher) { Assert-Signed $path $Publisher }
    $path
}
function Assert-Signed([string]$Path, [string]$Publisher) {
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    if ($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch $Publisher) { throw "$(Split-Path $Path -Leaf) is not signed by $Publisher" }
}
function Install-Msi([string]$Path, [string]$Extra = '') {
    $p = Start-Process msiexec.exe -ArgumentList "/i `"$Path`" /qn /norestart $Extra" -Wait -PassThru
    if ($p.ExitCode -notin 0, 3010) { throw "installer exit code $($p.ExitCode)" }
}
function New-Link([string]$Name, [string]$Target) {
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut("$menu\$Name.lnk")
    $link.TargetPath = $Target; $link.WorkingDirectory = Split-Path $Target
    $link.Save()
}

Part 'Google Chrome' {
    $target = "$programs\Google\Chrome\Application"
    if (-not (Test-Path -LiteralPath "$target\chrome.exe") -and -not (Test-Path -LiteralPath "$files\Chrome\chrome.exe")) {
        Install-Msi (Get-Signed 'https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi' 'chrome.msi' 'Google LLC')
        return
    }
    Copy-App 'Chrome' $target 'chrome.exe'
    New-Link 'Google Chrome' "$target\chrome.exe"
}
# A copied Chrome does not update itself. Tell Google's updater it is there, then install the updater
# (it is on the media, nothing is downloaded now). Its first update also installs Chrome properly.
Part 'Chrome updater' {
    if (Get-Service -Name 'GoogleUpdater*' -ErrorAction SilentlyContinue) { return }
    $updater = "$files\ChromeUpdater\updater.exe"
    if (-not (Test-Path -LiteralPath $updater)) {
        if (-not (Test-Path -LiteralPath "$files\Chrome")) { return }    # Chrome's own installer brought it
        throw 'the updater is not on the media'
    }
    $version = (Get-Item -LiteralPath "$programs\Google\Chrome\Application\chrome.exe").VersionInfo.ProductVersion
    $id = '{8A69D345-D564-463c-AFF1-A69D9E530F96}'    # Google Chrome
    $base = 'HKLM:\SOFTWARE\WOW6432Node\Google\Update'
    foreach ($key in "$base\Clients\$id", "$base\ClientState\$id") {
        New-Item -Path $key -Force | Out-Null
        Set-ItemProperty -Path $key -Name pv -Value $version
    }
    Set-ItemProperty -Path "$base\Clients\$id" -Name name -Value 'Google Chrome'
    Set-ItemProperty -Path "$base\ClientState\$id" -Name ap -Value '-arch_x64-statsdef_1'    # 64-bit stable
    Set-ItemProperty -Path "$base\ClientState\$id" -Name lang -Value 'en'
    # not -Wait: that would also wait for the service it starts
    $p = Start-Process -FilePath $updater -ArgumentList '--install', '--system' -PassThru
    $null = $p.Handle
    if (-not $p.WaitForExit(5 * 60000)) { throw 'the updater was still installing after 5 minutes' }
    if ($p.ExitCode) { throw "the updater's exit code was $($p.ExitCode)" }
    if (-not (Get-Service -Name 'GoogleUpdater*' -ErrorAction SilentlyContinue)) { throw 'the updater service is missing' }
}
Part 'MobaXterm' {
    $target = "$programs\MobaXterm"
    if (-not (Test-Path -LiteralPath "$files\MobaXterm")) {
        $exe = Get-ChildItem -LiteralPath $target -Filter 'MobaXterm*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $exe) {
            $page = Get-Content -LiteralPath (Get-Signed 'https://mobaxterm.mobatek.net/download-home-edition.html' 'moba.html') -Raw
            $url = [regex]::Matches($page, 'https://download\.mobatek\.net/[^"'' ]+/MobaXterm_Portable_v[\d.]+\.zip') |
                ForEach-Object Value | Sort-Object { [version]([regex]::Match($_, '_v([\d.]+)\.zip').Groups[1].Value) } | Select-Object -Last 1
            if (-not $url) { throw 'no portable zip found on the MobaXterm download page' }
            Expand-Archive -LiteralPath (Get-Signed $url 'moba.zip') -DestinationPath $target -Force
            $exe = Get-ChildItem -LiteralPath $target -Filter 'MobaXterm*.exe' | Select-Object -First 1
            Assert-Signed $exe.FullName 'Mobatek'
        }
        New-Link 'MobaXterm' $exe.FullName
        return
    }
    $exe = Get-ChildItem -LiteralPath "$files\MobaXterm" -Filter 'MobaXterm*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $exe) { throw 'MobaXterm is not on the media' }
    Copy-App 'MobaXterm' $target $exe.Name
    New-Link 'MobaXterm' "$target\$($exe.Name)"
}
Part 'OpenSSH server' {
    $target = "$programs\OpenSSH"
    if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue) -and -not (Test-Path -LiteralPath "$files\OpenSSH\sshd.exe")) {
        $msi = Get-ChildItem -Path "$(Split-Path $PSScriptRoot)\Installers\OpenSSH-Win64-*.msi" -ErrorAction SilentlyContinue | Select-Object -Last 1
        if (-not $msi) { throw 'the OpenSSH installer is missing' }
        Assert-Signed $msi.FullName 'O=Microsoft Corporation'
        Install-Msi $msi.FullName 'ADDLOCAL=Server'
    }
    if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
        Copy-App 'OpenSSH' $target 'sshd.exe'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$target\install-sshd.ps1" | Out-Null
        if ($LASTEXITCODE) { throw "install-sshd.ps1 exit code $LASTEXITCODE" }
    }
    Set-Service -Name sshd -StartupType Automatic
    try { Start-Service -Name sshd } catch { }    # during setup it may only start after the next boot
    # every network type, public ones too
    if (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue) {
        Set-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -Profile Any -Enabled True
    } else {
        New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Direction Inbound `
            -Protocol TCP -LocalPort 22 -Action Allow -Profile Any | Out-Null
    }
}
Part 'Remote Desktop' {
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0 -Type DWord
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name UserAuthentication -Value 1 -Type DWord
    & netsh.exe advfirewall firewall set rule group="@FirewallAPI.dll,-28752" new enable=Yes | Out-Null
    if ($LASTEXITCODE) { throw 'could not open the firewall for Remote Desktop' }
}
Part 'Maximum performance power plan' {
    $name = 'Ultra-pico maximum performance'
    $guid = [regex]::Match((& powercfg.exe /list | Where-Object { $_ -match [regex]::Escape($name) } | Select-Object -First 1), '[0-9a-f-]{36}').Value
    if (-not $guid) {
        # Ultimate Performance, or High performance where Windows does not have it
        foreach ($base in 'e9a42b02-d5df-448d-aa00-03f14749eb61', '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c') {
            $guid = [regex]::Match("$(& powercfg.exe /duplicatescheme $base)", '[0-9a-f-]{36}').Value
            if ($guid) { break }
        }
        if (-not $guid) { throw 'no performance power plan available' }
        & powercfg.exe /changename $guid $name | Out-Null
    }
    & powercfg.exe /setactive $guid
    if ($LASTEXITCODE) { throw 'could not activate the power plan' }
    foreach ($setting in 'standby-timeout-ac', 'standby-timeout-dc', 'hibernate-timeout-ac', 'hibernate-timeout-dc', 'disk-timeout-ac', 'disk-timeout-dc') {
        & powercfg.exe /change $setting 0
    }
}
if ($script:bad) { "$($script:bad) failed"; exit 2 }
if (-not $Preview) { 'Chrome and its updater, MobaXterm, OpenSSH, Remote Desktop and power plan are in place' }
exit 0
