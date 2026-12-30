#Requires -Version 5.1
# Fetches the apps Ultra-pico copies onto the PC and unpacks them into ready-to-copy folders:
#   <Out>\Chrome  <Out>\ChromeUpdater  <Out>\MobaXterm  <Out>\OpenSSH  and versions.txt
# Used by the GitHub workflow pico-files.yml and for the local build. Needs 7-Zip.
# -Check downloads nothing: it prints what each source serves right now (the workflow's cache key).
param(
    [string]$Out,
    [switch]$Check,
    [string]$Downloads = (Join-Path $env:TEMP 'ultra-pico-downloads')   # a file already there is not fetched again
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
# what is current
$chromeUrl = 'https://dl.google.com/chrome/install/ChromeStandaloneSetup64.exe'
$head = Invoke-WebRequest $chromeUrl -Method Head -UseBasicParsing -TimeoutSec 60
$chromeTag = "$($head.Headers['ETag'])" -replace '[^0-9A-Za-z]'
if (-not $chromeTag) { $chromeTag = "$($head.Headers['Content-Length'])" }
$page = (Invoke-WebRequest 'https://mobaxterm.mobatek.net/download-home-edition.html' -UseBasicParsing -TimeoutSec 60).Content
$mobaUrl = [regex]::Matches($page, 'https://download\.mobatek\.net/[^"'' ]+/MobaXterm_Portable_v[\d.]+\.zip') |
    ForEach-Object Value | Sort-Object { [version]([regex]::Match($_, '_v([\d.]+)\.zip').Groups[1].Value) } | Select-Object -Last 1
if (-not $mobaUrl) { throw 'no portable zip found on the MobaXterm download page' }
$mobaVersion = [regex]::Match($mobaUrl, '_v([\d.]+)\.zip').Groups[1].Value
$headers = @{}; if ($env:GH_TOKEN) { $headers.Authorization = "Bearer $env:GH_TOKEN" }
$release = Invoke-RestMethod 'https://api.github.com/repos/PowerShell/Win32-OpenSSH/releases/latest' -Headers $headers -TimeoutSec 60
$sshAsset = $release.assets | Where-Object name -eq 'OpenSSH-Win64.zip' | Select-Object -First 1
if (-not $sshAsset) { throw 'the latest OpenSSH release has no OpenSSH-Win64.zip' }
if ($Check) { return "chrome-${chromeTag}_moba-${mobaVersion}_ssh-$($release.tag_name)" }
if (-not $Out) { throw '-Out is required' }

$zip = Join-Path $env:ProgramFiles '7-Zip\7z.exe'
if (-not (Test-Path -LiteralPath $zip)) { throw '7-Zip is needed to unpack Chrome' }
New-Item -ItemType Directory -Path $Out, $Downloads -Force | Out-Null

function Get-File($Url, $Name) {
    $path = Join-Path $Downloads $Name
    if (-not (Test-Path -LiteralPath $path)) {
        Invoke-WebRequest $Url -OutFile "$path.part" -UseBasicParsing -TimeoutSec 900
        Move-Item -LiteralPath "$path.part" -Destination $path
    }
    $path
}
function Expand-To($Archive, $Folder) {
    & $zip x $Archive "-o$Folder" -y | Out-Null
    if ($LASTEXITCODE) { throw "could not unpack $Archive" }
}
function Assert-Signed($Path, $Publisher) {
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    if ($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch $Publisher) {
        throw "$(Split-Path $Path -Leaf) is not signed by $Publisher ($($s.Status))"
    }
}
function Set-Folder($Name, $From) {
    $to = Join-Path $Out $Name
    Remove-Item -LiteralPath $to -Recurse -Force -ErrorAction SilentlyContinue
    Copy-Item -LiteralPath $From -Destination $to -Recurse
}

$work = Join-Path $env:TEMP "ultra-pico-unpack-$PID"
try {
    # Chrome: Google's offline installer is archives inside archives, down to the program folder
    $setup = Get-File $chromeUrl "ChromeStandaloneSetup64-$chromeTag.exe"
    Assert-Signed $setup 'Google LLC'
    $next = $setup; $chrome = $null
    for ($level = 0; $level -lt 6 -and -not $chrome; $level++) {
        Expand-To $next "$work\chrome\$level"
        $chrome = Get-ChildItem -LiteralPath "$work\chrome\$level" -Recurse -File -Filter chrome.exe | Select-Object -First 1
        $next = (Get-ChildItem -LiteralPath "$work\chrome\$level" -Recurse -File | Sort-Object Length -Descending | Select-Object -First 1).FullName
    }
    if (-not $chrome) { throw 'chrome.exe was not found in the installer' }
    Assert-Signed $chrome.FullName 'Google LLC'
    $chromeVersion = $chrome.VersionInfo.ProductVersion
    Set-Folder 'Chrome' $chrome.DirectoryName
    # Google's updater, from the same installer: without it a copied Chrome never updates
    $updater = Get-ChildItem -LiteralPath "$work\chrome" -Recurse -File -Filter updater.exe | Select-Object -First 1
    if (-not $updater) { throw 'updater.exe was not found in the installer' }
    Assert-Signed $updater.FullName 'Google LLC'
    New-Item -ItemType Directory -Path "$work\updater" | Out-Null
    Get-ChildItem -LiteralPath $updater.DirectoryName -File | Copy-Item -Destination "$work\updater"
    Set-Folder 'ChromeUpdater' "$work\updater"

    # MobaXterm Home Edition, portable: the newest zip on the download page
    $moba = Get-File $mobaUrl (Split-Path $mobaUrl -Leaf)
    Expand-To $moba "$work\moba"
    Get-ChildItem -LiteralPath "$work\moba" -Filter *.exe | ForEach-Object { Assert-Signed $_.FullName 'Mobatek' }
    Set-Folder 'MobaXterm' "$work\moba"

    # OpenSSH: Microsoft's zip from GitHub
    $ssh = Get-File $sshAsset.browser_download_url "OpenSSH-Win64-$($release.tag_name).zip"
    Expand-To $ssh "$work\ssh"
    Assert-Signed "$work\ssh\OpenSSH-Win64\sshd.exe" 'Microsoft'
    Set-Folder 'OpenSSH' "$work\ssh\OpenSSH-Win64"

    $versions = "Chrome $chromeVersion", "MobaXterm $mobaVersion", "OpenSSH $($release.tag_name)"
    Set-Content -LiteralPath (Join-Path $Out 'versions.txt') -Value $versions -Encoding ASCII
    $versions
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
