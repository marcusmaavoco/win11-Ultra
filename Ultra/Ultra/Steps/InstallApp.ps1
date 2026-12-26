param(
    [Parameter(Mandatory)][string]$Name,
    [switch]$Check,                                    # only report which sources resolve, install nothing
    [string]$AppsDir,
    [string]$DownloadsDir                              # testing only
)
# Tries winget library -> Microsoft Store -> GitHub release -> your own file in Apps\Installers.
# Exit 0 installed, 3010 installed but needs a restart, 1 every source failed.
$ErrorActionPreference = 'Stop'
# $PSScriptRoot is empty inside param() when Windows PowerShell runs a file, so it is set here
if (-not $AppsDir) { $AppsDir = Join-Path $PSScriptRoot '..\Apps' }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$app = Get-Content -LiteralPath "$AppsDir\apps.json" -Raw | ConvertFrom-Json | ForEach-Object { $_ } |
    Where-Object name -eq $Name | Select-Object -First 1
if (-not $app) { "$Name is not in apps.json"; exit 1 }

# runs a program with a time limit, so a hung source still lets the next one try
function Invoke-Program($Exe, $Arguments, $Minutes = 15) {
    $start = @{ FilePath = $Exe; PassThru = $true; NoNewWindow = $true }
    if ($Arguments) { $start.ArgumentList = $Arguments }
    $p = Start-Process @start
    $null = $p.Handle
    if (-not $p.WaitForExit($Minutes * 60000)) {
        & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null
        throw "timed out after $Minutes minutes"
    }
    $p.ExitCode
}

function Get-Winget {
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $alias = "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe"
    if (Test-Path -LiteralPath $alias) { return $alias }
    throw 'winget is not available'
}

function Install-WithWinget($Id, $Source) {
    $winget = Get-Winget
    $common = "--id `"$Id`" -e --source $Source --accept-source-agreements --disable-interactivity"
    if ($app.arch) { $common += " --architecture $($app.arch)" }
    if ($Check) { return Invoke-Program $winget "show $common" 3 }
    $extra = '--silent --accept-package-agreements --verbose-logs'
    if ($app.scope -and $Source -eq 'winget') { $extra += " --scope $($app.scope)" }
    if ($app.override -and $Source -eq 'winget') { $extra += " --override `"$($app.override)`"" }
    $code = Invoke-Program $winget "install $common $extra"
    # already installed / nothing newer
    if ($code -in -1978335189, -1978335135, -1978334963) { return 0 }
    if ($code -in -1978334967, -1978334965) { return 3010 }
    $code
}

function Install-File($Path, $Arguments) {
    # files from the internet or a zip carry a mark that makes Windows ask before running them
    Unblock-File -LiteralPath $Path -ErrorAction SilentlyContinue
    switch -regex ($Path) {
        '\.msi$' { return Invoke-Program 'msiexec.exe' "/i `"$Path`" /qn /norestart $Arguments" }
        '\.(msix|msixbundle)$' {
            Add-AppxProvisionedPackage -Online -PackagePath $Path -SkipLicense | Out-Null
            return 0
        }
        default {
            if (-not $Arguments) { throw 'no silent install arguments for this .exe' }
            return Invoke-Program $Path $Arguments
        }
    }
}

function Install-FromGitHub {
    $release = Invoke-RestMethod "https://api.github.com/repos/$($app.github.repo)/releases/latest" `
        -Headers @{ 'User-Agent' = 'Ultra-Setup' } -TimeoutSec 60
    $asset = $release.assets | Where-Object name -match $app.github.asset | Select-Object -First 1
    if (-not $asset) { throw "no matching file in release $($release.tag_name)" }
    if ($Check) { Write-Host "  $($asset.name)"; return 0 }
    if ($app.defenderExclude -and $asset.digest -notlike 'sha256:*') { throw 'no checksum to verify, not running it with Defender excluded' }
    $work = if ($app.defenderExclude) { $guardDir } else { Join-Path $env:TEMP 'ultra-apps' }
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $path = Join-Path $work $asset.name
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest $asset.browser_download_url -OutFile $path -UseBasicParsing -TimeoutSec 900
    try {
        if ($asset.digest -like 'sha256:*' -and (Get-FileHash -LiteralPath $path).Hash -ne $asset.digest.Substring(7)) {
            throw 'download does not match the checksum GitHub lists'
        }
        $signature = (Get-AuthenticodeSignature -LiteralPath $path).Status
        if ($signature -ne 'Valid' -and -not $app.allowUnsigned) { throw "signature check: $signature" }
        Install-File $path $app.github.args
    } finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
}

function Get-LocalFile {
    Get-ChildItem -LiteralPath "$AppsDir\Installers" -File -ErrorAction SilentlyContinue |
        Where-Object Name -match $app.file | Sort-Object LastWriteTime | Select-Object -Last 1
}

$sources = @()
if ($app.winget) { $sources += @{ Label = 'winget'; Run = { Install-WithWinget $app.winget 'winget' } } }
if ($app.store)  { $sources += @{ Label = 'Microsoft Store'; Run = { Install-WithWinget $app.store 'msstore' } } }
if ($app.github) { $sources += @{ Label = 'GitHub'; Run = { Install-FromGitHub } } }
if ($app.file)   { $sources += @{ Label = 'your file'; Run = {
    $local = Get-LocalFile
    if (-not $local) { throw 'no installer file in Apps\Installers' }
    if ($Check) { return 0 }
    Install-File $local.FullName $app.args
} } }

# some installers are not run at all, only left for the user to start
if ($app.copyToDownloads -and -not $Check) {
    $local = Get-LocalFile
    if (-not $local) { "No installer file for $Name in Apps\Installers"; exit 1 }
    if (-not $DownloadsDir) { $DownloadsDir = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path }
    New-Item -ItemType Directory -Path $DownloadsDir -Force | Out-Null
    $copy = Copy-Item -LiteralPath $local.FullName -Destination $DownloadsDir -Force -PassThru
    Unblock-File -LiteralPath $copy.FullName -ErrorAction SilentlyContinue
    "Left in Downloads, run it yourself: $($local.Name)"
    exit 0
}

# For an app Defender wrongly flags ("defenderExclude" in apps.json): the exception covers only its
# program folder, plus a download folder that only administrators can write to, removed afterwards.
$guardDir = "$env:ProgramFiles\Ultra-download"
function Start-Guard {
    if (-not $app.defenderExclude -or $Check) { return }
    New-Item -ItemType Directory -Path $guardDir -Force | Out-Null
    try { Add-MpPreference -ExclusionPath $app.defenderExclude, $guardDir }
    catch { Write-Host "Defender exception could not be added: $($_.Exception.Message)" }
}
function Stop-Guard([bool]$Installed) {
    if (-not $app.defenderExclude -or $Check) { return }
    $paths = @($guardDir)
    if (-not $Installed) { $paths += $app.defenderExclude }   # nothing installed, leave no exception behind
    try { Remove-MpPreference -ExclusionPath $paths } catch { }
    Remove-Item -LiteralPath $guardDir -Recurse -Force -ErrorAction SilentlyContinue
}
Start-Guard

$timer = [Diagnostics.Stopwatch]::StartNew()
$failed = @()
foreach ($s in $sources) {
    Write-Host "Trying $($s.Label)..."
    try {
        $code = @(& $s.Run)[-1]
        if ($code -in 0, 1638) { $result = 0 } elseif ($code -in 3010, 1641) { $result = 3010 }
        else { throw "exit code $code" }
        if ($Check) { "OK    $($s.Label)"; continue }
        "Installed from $($s.Label) in $([int]$timer.Elapsed.TotalSeconds) s$(if ($failed) { " (after: $($failed -join '; '))" })"
        Stop-Guard $true
        exit $result
    } catch {
        $failed += "$($s.Label): $($_.Exception.Message)"
        if ($Check) { "FAIL  $($s.Label): $($_.Exception.Message)" }
    }
}
if ($Check) { exit 0 }
Stop-Guard $false
"Not installed. $($failed -join '; ')"
exit 1
