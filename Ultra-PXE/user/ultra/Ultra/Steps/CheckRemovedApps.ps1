param([Parameter(Mandatory)][string]$Config)
$ErrorActionPreference = 'Stop'   # a failed query must not read as "all removed"
trap { "Could not check installed apps: $($_.Exception.Message)"; exit 1 }
$wanted = (Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json).Apps | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() }
$installed = @(Get-AppxPackage -AllUsers | Select-Object -ExpandProperty Name)
# some IDs are only part of the package name, so match the way Win11Debloat does
$left = @($wanted | Where-Object { $id = $_; $installed | Where-Object { $_ -like "*$id*" } })
if ($left) {
    $left | ForEach-Object { "Still installed: $_" }
    "$($left.Count) still installed: $($left -join ', ')"
    exit 2
}
"None of the $(@($wanted).Count) listed apps are installed"
exit 0
