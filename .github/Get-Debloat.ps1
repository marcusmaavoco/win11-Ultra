# Puts the newest Win11Debloat release into the projects, downloading it only once.
# Used by the GitHub workflows and by the local build. Runs on Windows PowerShell and pwsh.
#   -Check                      downloads nothing, prints the newest release tag (the workflows' cache key)
#   -Cache <folder>             where releases are kept, one folder per tag
#   -Target <Win11Debloat dirs> folders to replace with that release
#   -Config <json files>        every option they switch on must still exist, or nothing is changed
param(
    [switch]$Check,
    [string]$Cache,
    [string[]]$Target = @(),
    [string[]]$Config = @()
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$headers = @{ 'User-Agent' = 'Ultra-Setup' }
if ($env:GH_TOKEN) { $headers.Authorization = "Bearer $env:GH_TOKEN" }
$release = Invoke-RestMethod 'https://api.github.com/repos/Raphire/Win11Debloat/releases/latest' -Headers $headers -TimeoutSec 60
$tag = $release.tag_name
if ($tag -notmatch '^[\w.-]+$') { throw "unexpected release tag: $tag" }
if ($Check) { return $tag }
if (-not $Cache) { throw '-Cache is required' }

# the parts the setup runs; the release also holds launchers it does not need
$parts = 'Assets', 'Config', 'Regfiles', 'Schemas', 'Scripts', 'LICENSE', 'Win11Debloat.ps1'
[IO.Directory]::SetCurrentDirectory((Get-Location).ProviderPath)
$kept = Join-Path $Cache $tag
if (-not (Test-Path -LiteralPath (Join-Path $kept 'Win11Debloat.ps1'))) {
    $asset = $release.assets | Where-Object name -eq 'Win11Debloat.zip' | Select-Object -First 1
    if (-not $asset -or $asset.digest -notlike 'sha256:*') { throw "release $tag has no Win11Debloat.zip with a checksum" }
    New-Item -ItemType Directory -Path $Cache -Force | Out-Null
    $zip = Join-Path $Cache "$tag.zip"
    Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing -TimeoutSec 900
    if ((Get-FileHash -LiteralPath $zip).Hash -ne $asset.digest.Substring(7)) { throw 'the download does not match its checksum' }
    $unpacked = Join-Path $Cache "$tag.unpack"
    Remove-Item -LiteralPath $unpacked, $kept -Recurse -Force -ErrorAction SilentlyContinue
    # entry by entry: the zip may use "\" in names, which Linux would take as part of a file name
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $root = [IO.Path]::GetFullPath($unpacked) + [IO.Path]::DirectorySeparatorChar
    New-Item -ItemType Directory -Path $unpacked -Force | Out-Null
    $archive = [IO.Compression.ZipFile]::OpenRead([IO.Path]::GetFullPath($zip))
    try {
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName -replace '\\', '/'
            if ($name.EndsWith('/')) { continue }
            $to = [IO.Path]::GetFullPath((Join-Path $unpacked $name))
            if (-not $to.StartsWith($root)) { throw "the zip points outside its folder: $name" }
            New-Item -ItemType Directory -Path (Split-Path $to) -Force | Out-Null
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $to, $true)
        }
    } finally { $archive.Dispose() }
    $script = Get-ChildItem -LiteralPath $unpacked -Recurse -File -Filter Win11Debloat.ps1 | Select-Object -First 1
    if (-not $script) { throw 'Win11Debloat.ps1 is not in the release' }
    New-Item -ItemType Directory -Path $kept -Force | Out-Null
    foreach ($p in $parts) { Copy-Item -LiteralPath (Join-Path $script.DirectoryName $p) -Destination $kept -Recurse }
    Remove-Item -LiteralPath $unpacked, $zip -Recurse -Force
}

$known = (Get-Content -LiteralPath (Join-Path (Join-Path $kept 'Config') 'Features.json') -Raw | ConvertFrom-Json).Features.FeatureId
foreach ($file in $Config) {
    $gone = @((Get-Content -LiteralPath $file -Raw | ConvertFrom-Json).Tweaks | Where-Object { $_.Value -and $_.Name -notin $known })
    if ($gone) { throw "Win11Debloat $tag no longer has: $($gone.Name -join ', ') (used by $file)" }
}
foreach ($dir in $Target) {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    foreach ($p in $parts) { Copy-Item -LiteralPath (Join-Path $kept $p) -Destination $dir -Recurse }
}
"Win11Debloat $tag"
