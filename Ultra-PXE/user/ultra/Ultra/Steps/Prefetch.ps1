# Downloads the installers ahead while other apps are installing (started by Ultra.ps1).
# Each download is claimed first, so InstallApp.ps1 and this never fetch the same file twice.
param([string]$AppsDir)
$ErrorActionPreference = 'Continue'
if (-not $AppsDir) { $AppsDir = Join-Path $PSScriptRoot '..\Apps' }
$apps = @(Get-Content -LiteralPath "$AppsDir\apps.json" -Raw | ConvertFrom-Json | ForEach-Object { $_ } |
    Where-Object { $_.enabled -ne $false })
foreach ($category in 'Libraries', 'Apps') {
    foreach ($app in $apps | Where-Object category -eq $category) {
        $one = if ($app.group) { $app.group } else { $app }
        foreach ($a in $one) {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\InstallApp.ps1" -Name $a.name -AppsDir $AppsDir -Download |
                Where-Object { $_ -notmatch 'MB/s\s*$' }
        }
    }
}
