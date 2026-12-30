param(
    [Parameter(Mandatory)][string]$Name,
    [switch]$Check,                                    # only report which sources resolve, install nothing
    [string]$AppsDir,
    [switch]$Member,                                   # one app out of a group (ArtCraft)
    [switch]$Download,                                 # only fetch the installer ahead (Prefetch.ps1)
    [string]$CacheDir                                  # where fetched installers wait
)
# Tries GitHub release -> winget library -> Microsoft Store -> your own file in Apps\Installers.
# Every line printed is shown live in the setup window, so each one is written for a person.
# Exit 0 installed, 3010 installed but needs a restart, 1 every source failed.
$ErrorActionPreference = 'Stop'
# $PSScriptRoot is empty inside param() when Windows PowerShell runs a file, so it is set here
if (-not $AppsDir) { $AppsDir = Join-Path $PSScriptRoot '..\Apps' }
# next to the setup's own files, where only administrators can write
if (-not $CacheDir) { $CacheDir = Join-Path $PSScriptRoot '..\cache' }
# msiexec cannot open a path with ".." in it
$AppsDir = [IO.Path]::GetFullPath($AppsDir); $CacheDir = [IO.Path]::GetFullPath($CacheDir)
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$app = Get-Content -LiteralPath "$AppsDir\apps.json" -Raw | ConvertFrom-Json | ForEach-Object { $_ } |
    ForEach-Object { if ($Member) { $_.group } else { $_; $_.group } } |
    Where-Object name -eq $Name | Select-Object -First 1
if (-not $app) { "$Name is not in apps.json"; exit 1 }

# a group (ArtCraft) is one row in the window: install its apps one after another
if ($app.group) {
    $n = 0; $failed = @(); $restart = $false
    foreach ($one in $app.group) {
        $n++
        $prefix = "[$n/$($app.group.Count)] $($one.name)"
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-Name', $one.name, '-AppsDir', $AppsDir, '-Member')
        if ($Check) { $arguments += '-Check' }
        & powershell.exe @arguments | ForEach-Object { Write-Host "${prefix}: $_" }
        if ($LASTEXITCODE -eq 3010) { $restart = $true } elseif ($LASTEXITCODE -ne 0) { $failed += $one.name }
    }
    $done = $app.group.Count - $failed.Count
    "$done of $($app.group.Count) $Name apps installed$(if ($failed) { ". Failed: $($failed -join ', ')" })"
    if (-not $done) { exit 1 }
    if ($failed) { exit 2 }
    if ($restart) { exit 3010 }
    exit 0
}

$times = New-Object Collections.ArrayList     # "download 12 s", "install 26 s"
function Format-Seconds($Watch) { "$([int]$Watch.Elapsed.TotalSeconds) s" }

# runs a program with a time limit, so a hung source still lets the next one try
# $Status is asked every second what to show while it runs
function Invoke-Program($Exe, $Arguments, $Minutes = 15, [scriptblock]$Status, $OutputFile) {
    $start = @{ FilePath = $Exe; PassThru = $true; NoNewWindow = $true }
    if ($Arguments) { $start.ArgumentList = $Arguments }
    if ($OutputFile) { $start.RedirectStandardOutput = $OutputFile }
    $p = Start-Process @start
    $null = $p.Handle
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $last = ''
    while (-not $p.WaitForExit(1000)) {
        if ($watch.Elapsed.TotalMinutes -gt $Minutes) {
            & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null
            throw "timed out after $Minutes minutes"
        }
        if ($Status) { $text = & $Status; if ($text -and $text -ne $last) { Write-Host $text; $last = $text } }
    }
    $p.ExitCode
}

# turns what winget has printed so far into one plain sentence about what it is doing now
function Get-WingetPhase([string]$Text) {
    $now = $null
    foreach ($line in $Text -split "[`r`n]+") {
        if ($line -match '^\s*Downloading\s+https?://([^/\s]+)') { $now = @{ phase = 'download'; text = "Downloading from $($Matches[1])" } }
        elseif ($now -and $now.phase -eq 'download' -and $line -match '([\d.]+ [KMG]?B)\s*/\s*([\d.]+ [KMG]?B)') { $now.size = "$($Matches[1]) of $($Matches[2])" }
        elseif ($line -match 'verified installer hash') { $now = @{ phase = 'check'; text = 'Download finished, checking the file' } }
        elseif ($line -match 'Starting package install') { $now = @{ phase = 'install'; text = 'Running the installer' } }
        elseif ($line -match 'Installing dependencies|requires the following dependencies') { $now = @{ phase = 'deps'; text = 'Installing what it depends on' } }
        elseif ($line -match 'Successfully installed') { $now = @{ phase = 'done'; text = 'Installer finished' } }
    }
    $now
}
function Get-Winget {
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $alias = "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe"
    if (Test-Path -LiteralPath $alias) { return $alias }
    throw 'winget is not available'
}

# another installer still running (the sign-in scripts, or a wrapper's own MSI): wait for our turn
function Invoke-WhenFree([scriptblock]$Run) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $code = @(& $Run)[-1]
        # msiexec 1618, winget INSTALL_IN_PROGRESS
        if ($code -notin 1618, -1978334974 -or $watch.Elapsed.TotalMinutes -gt 5) { return $code }
        Write-Host "Waiting for another installer to finish... $(Format-Seconds $watch)"
        Start-Sleep -Seconds 10
    }
}

function Install-WithWinget($Id, $Source) {
    $winget = Get-Winget
    $common = "--id `"$Id`" -e --source $Source --accept-source-agreements --disable-interactivity"
    if ($app.arch) { $common += " --architecture $($app.arch)" }
    if ($Check) { return Invoke-Program $winget "show $common" 3 }
    $extra = '--silent --accept-package-agreements'
    # with the x64 one installed, winget takes the x86 one for the same package and installs nothing
    if ($app.arch -eq 'x86') { $extra += ' --force' }
    if ($app.scope -and $Source -eq 'winget') { $extra += " --scope $($app.scope)" }
    if ($app.override -and $Source -eq 'winget') { $extra += " --override `"$($app.override)`"" }
    $out = Join-Path $env:TEMP "ultra-winget-$PID.txt"
    $seen = @{ phase = 'search'; watch = [Diagnostics.Stopwatch]::StartNew() }
    $record = {
        $names = @{ search = 'search'; download = 'download'; check = 'file check'; install = 'install'; deps = 'dependencies' }
        if ($names[$seen.phase] -and $seen.watch.Elapsed.TotalSeconds -ge 1) { [void]$times.Add("$($names[$seen.phase]) $(Format-Seconds $seen.watch)") }
    }
    $status = {
        $now = Get-WingetPhase "$(Get-Content -LiteralPath $out -Raw -Encoding UTF8 -ErrorAction SilentlyContinue)"
        if (-not $now) { return "Looking up $($app.name) in $Source... $(Format-Seconds $seen.watch)" }
        if ($now.phase -ne $seen.phase) { & $record; $seen.phase = $now.phase; $seen.watch.Restart() }
        "$($now.text)$(if ($now.size) { ": $($now.size)" })... $(Format-Seconds $seen.watch)"
    }
    try {
        $code = Invoke-WhenFree { Invoke-Program $winget "install $common $extra" 15 $status $out }
        & $record
        # winget's own messages go to the log when it fails
        if ($code -ne 0) { Get-Content -LiteralPath $out -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ -match '[a-z]{3}' } | ForEach-Object { Write-Host "  winget: $_" } }
    } finally { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue }
    # already installed / nothing newer
    if ($code -in -1978335189, -1978335135, -1978334963) { return 0 }
    if ($code -in -1978334967, -1978334965) { return 3010 }
    $code
}
function Install-File($Path, $Arguments) {
    # files from the internet or a zip carry a mark that makes Windows ask before running them
    Unblock-File -LiteralPath $Path -ErrorAction SilentlyContinue
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $status = { "Running the installer... $(Format-Seconds $watch)" }
    Write-Host 'Running the installer...'
    $code = Invoke-WhenFree { switch -regex ($Path) {
        '\.msi$' { Invoke-Program 'msiexec.exe' "/i `"$Path`" /qn /norestart $Arguments" 15 $status; break }
        '\.(msix|msixbundle)$' { Add-AppxProvisionedPackage -Online -PackagePath $Path -SkipLicense | Out-Null; 0; break }
        default {
            if (-not $Arguments) { throw 'no silent install arguments for this .exe' }
            Invoke-Program $Path $Arguments 15 $status
        }
    } }
    [void]$times.Add("install $(Format-Seconds $watch)")
    $code
}

# downloads with a line every second: how much, how fast
function Save-Url($Url, $Path, $Label) {
    $request = [Net.WebRequest]::Create($Url)
    if ($request -is [Net.HttpWebRequest]) { $request.UserAgent = 'Ultra-Setup'; $request.Timeout = 60000; $request.ReadWriteTimeout = 60000 }
    $response = $request.GetResponse()
    $total = $response.ContentLength
    $in = $response.GetResponseStream()
    $out = [IO.File]::Create($Path)
    try {
        $buffer = New-Object byte[] 1MB
        $done = [long]0; $next = 0.0
        $watch = [Diagnostics.Stopwatch]::StartNew()
        while (($read = $in.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $out.Write($buffer, 0, $read); $done += $read
            $seconds = $watch.Elapsed.TotalSeconds
            if ($seconds -ge $next) {
                $next = $seconds + 1
                $of = if ($total -gt 0) { " of {0:N0} MB ({1:P0})" -f ($total / 1MB), ($done / $total) } else { '' }
                Write-Host ('Downloading {0}: {1:N0} MB{2} at {3:N1} MB/s' -f $Label, ($done / 1MB), $of, ($done / 1MB / [Math]::Max($seconds, 0.1)))
            }
            if ($watch.Elapsed.TotalMinutes -gt 15) { throw 'download took more than 15 minutes' }
        }
        if ($total -gt 0 -and $done -ne $total) { throw "download stopped early ($done of $total bytes)" }
    } finally { $out.Dispose(); $in.Dispose(); $response.Close() }
    [void]$times.Add(('download {0:N0} MB in {1}' -f ($done / 1MB), (Format-Seconds $watch)))
}

# ---------- installers fetched ahead ----------
$slot = Join-Path $CacheDir ($Name -replace '[^\w.+-]', '_')
$ready = Join-Path $slot 'ready'      # holds the name of the finished file
$claim = Join-Path $slot 'claim'      # holds the process that is downloading
function Request-Claim {
    New-Item -ItemType Directory -Path $slot -Force | Out-Null
    try {
        $f = [IO.File]::Open($claim, 'CreateNew')
        $bytes = [Text.Encoding]::ASCII.GetBytes("$PID")
        $f.Write($bytes, 0, $bytes.Length); $f.Dispose(); $true
    } catch { $false }
}
# the fetched file, waiting for a download that is still running
function Get-Fetched {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $ready)) {
        if (-not (Test-Path -LiteralPath $claim)) { return }
        $owner = Get-Content -LiteralPath $claim -ErrorAction SilentlyContinue
        if (-not $owner -or $owner -eq "$PID" -or -not (Get-Process -Id $owner -ErrorAction SilentlyContinue) -or $watch.Elapsed.TotalMinutes -gt 15) { return }
        Write-Host "Finishing the download... $(Format-Seconds $watch)"
        Start-Sleep -Seconds 2
    }
    $file = Join-Path $slot (Get-Content -LiteralPath $ready -Encoding UTF8)
    if (Test-Path -LiteralPath $file) { $file }
}
# only installers this script knows how to run silently by itself
function Test-Fetchable { $app.args -or $app.file -match 'msi\$$' }
# an .exe without known switches would not install: winget does that one itself
function Test-Runnable([string]$File) { $File -match '\.msi$' -or $app.args }

function Get-Release {
    $release = Invoke-RestMethod "https://api.github.com/repos/$($app.github.repo)/releases/latest" `
        -Headers @{ 'User-Agent' = 'Ultra-Setup' } -TimeoutSec 30
    $asset = $release.assets | Where-Object name -match $app.github.asset | Select-Object -First 1
    if (-not $asset) { throw "no matching file in release $($release.tag_name)" }
    @{ tag = $release.tag_name; asset = $asset }
}
# one check is enough: GitHub's own checksum, or the publisher's signature when GitHub lists none
function Confirm-Download($Asset, $Path) {
    if ($Asset.digest -like 'sha256:*') {
        if ((Get-FileHash -LiteralPath $Path).Hash -ne $Asset.digest.Substring(7)) { throw 'download does not match the checksum GitHub lists' }
    } elseif (-not $app.allowUnsigned) {
        $signature = (Get-AuthenticodeSignature -LiteralPath $Path).Status
        if ($signature -ne 'Valid') { throw "signature check: $signature" }
    }
}
function Invoke-Prefetch {
    # an app Defender flags is only ever fetched inside its guarded folder, at install time
    if ($app.defenderExclude -or (Test-Path -LiteralPath $ready)) { return }
    if (-not $app.github -and -not ($app.winget -and (Test-Fetchable))) { return }
    if (-not (Request-Claim)) { return }
    try {
        if ($app.github) {
            $r = Get-Release
            $file = $r.asset.name
            Save-Url $r.asset.browser_download_url (Join-Path $slot $file) "$($app.name) $($r.tag)"
            Confirm-Download $r.asset (Join-Path $slot $file)
        } else {
            $arguments = "download --id `"$($app.winget)`" -e --source winget --accept-source-agreements --accept-package-agreements --disable-interactivity -d `"$slot`""
            if ($app.arch) { $arguments += " --architecture $($app.arch)" }
            if ($app.scope) { $arguments += " --scope $($app.scope)" }
            if (-not $app.args) { $arguments += ' --installer-type wix' }
            $code = Invoke-Program (Get-Winget) $arguments 15 $null (Join-Path $slot 'winget.txt')
            if ($code -ne 0) { throw "winget download: exit code $code" }
            $file = (Get-ChildItem -LiteralPath $slot -File | Where-Object Extension -in '.exe', '.msi' | Select-Object -First 1).Name
            if (-not $file -or -not (Test-Runnable $file)) { throw 'winget gave nothing that can be run from here' }
        }
        Set-Content -LiteralPath $ready -Value $file -Encoding UTF8
        "Downloaded ahead: $($app.name)"
    } catch {
        "Could not download $($app.name) ahead: $($_.Exception.Message)"
        Remove-Item -LiteralPath $slot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Install-FromGitHub {
    $fetched = Get-Fetched
    if ($fetched) { return Install-File $fetched $app.github.args }
    Write-Host "Looking up the newest $($app.name) on GitHub..."
    $r = Get-Release
    $asset = $r.asset
    if ($Check) { Write-Host "  $($asset.name)"; return 0 }
    $hashed = $asset.digest -like 'sha256:*'
    if ($app.defenderExclude -and -not $hashed) { throw 'no checksum to verify, not running it with Defender excluded' }
    $work = if ($app.defenderExclude) { $guardDir } else { Join-Path $env:TEMP 'ultra-apps' }
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $path = Join-Path $work $asset.name
    try {
        Save-Url $asset.browser_download_url $path "$($app.name) $($r.tag)"
        Confirm-Download $asset $path
        Install-File $path $app.github.args
    } finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
}
function Get-LocalFile {
    Get-ChildItem -LiteralPath "$AppsDir\Installers" -File -ErrorAction SilentlyContinue |
        Where-Object Name -match $app.file | Sort-Object LastWriteTime | Select-Object -Last 1
}

$sources = @()
if ($app.github) { $sources += @{ Label = 'GitHub'; Run = { Install-FromGitHub } } }
# claiming it here tells the downloader to leave it alone; if that fails, it has it already
$fetching = -not $Download -and -not $Check -and -not (Request-Claim)
if ($app.winget) {
    if ($fetching -and (Test-Fetchable)) {
        $sources += @{ Label = 'winget (downloaded ahead)'; Run = {
            $fetched = Get-Fetched
            if (-not $fetched) { throw 'not downloaded ahead' }
            Install-File $fetched $app.args
        } }
    }
}
if ($app.winget) { $sources += @{ Label = 'winget'; Run = { Install-WithWinget $app.winget 'winget' } } }
if ($app.store)  { $sources += @{ Label = 'Microsoft Store'; Run = { Install-WithWinget $app.store 'msstore' } } }if ($app.file)   { $sources += @{ Label = 'your file'; Run = {
    $local = Get-LocalFile
    if (-not $local) { throw 'no installer file in Apps\Installers' }
    if ($Check) { return 0 }
    Install-File $local.FullName $app.args
} } }

# For an app Defender wrongly flags ("defenderExclude" in apps.json): the exception covers only its
# program folder, plus a download folder that only administrators can write to, removed afterwards.
$guardDir = "$env:ProgramFiles\Ultra-download"
if ($Download) { Invoke-Prefetch; exit 0 }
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
    $times.Clear()
    try {
        $code = @(& $s.Run)[-1]
        if ($code -in 0, 1638) { $result = 0 } elseif ($code -in 3010, 1641) { $result = 3010 }
        else { throw "exit code $code" }
        if ($Check) { "OK    $($s.Label)"; continue }
        $detail = if ($times.Count) { " ($($times -join ', '))" }
        "Installed from $($s.Label) in $(Format-Seconds $timer)$detail$(if ($failed) { ". First tried $($failed -join '; ')" })"
        Stop-Guard $true
        exit $result
    } catch {
        $failed += "$($s.Label): $($_.Exception.Message)"
        if ($_.Exception.Message -eq 'not downloaded ahead') { $failed = @($failed | Select-Object -SkipLast 1); continue }
        if (-not $Check) { Write-Host "$($s.Label) did not work: $($_.Exception.Message)" }
        if ($Check) { "FAIL  $($s.Label): $($_.Exception.Message)" }
    }
}
if ($Check) { exit 0 }
Stop-Guard $false
"Not installed. $($failed -join '; ')"
exit 1
