# Paste into Schneegans: Computer name -> set by a PowerShell script.
# Returns a name like ULTRA-7K3QXM (Windows allows at most 15 characters).
$chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'   # no O/0 or I/1, which look alike
$random = -join (1..6 | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] })
"ULTRA-$random"
