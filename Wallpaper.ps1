# Paste into Schneegans: Wallpaper -> "Use a PowerShell script". Returns a random 4K gradient as JPEG bytes.
# No downloads or extra programs. -Seed repeats a particular wallpaper.
param([int]$Seed = [Guid]::NewGuid().GetHashCode(), [int]$Hue = -1)   # -Hue 0..359 picks the main colour
$ErrorActionPreference = 'Stop'

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
public static class SoftGradient {
    // spot: x, y (0..1), radius x, radius y, angle (radians), r, g, b
    // warp: strength, then frequency and phase for each direction
    public static byte[] Render(int width, int height, double[][] spots, double[] warp, double grain, double vignette, int seed) {
        // Colours change slowly, so they are computed on a small grid and stretched to full size.
        const int gw = 481, gh = 271;
        var field = new double[gw * gh * 3];
        double aspect = (double)width / height;
        for (int gy = 0; gy < gh; gy++) {
            for (int gx = 0; gx < gw; gx++) {
                double u = (double)gx / (gw - 1), v = (double)gy / (gh - 1);
                double wu = u + warp[0] * Math.Sin(v * warp[1] + warp[2]);   // bends the blobs
                double wv = v + warp[0] * Math.Sin(u * warp[3] + warp[4]);
                double r = 0, g = 0, b = 0, total = 1e-12;
                foreach (var s in spots) {
                    double dx = (wu - s[0]) * aspect, dy = wv - s[1];
                    double c = Math.Cos(s[4]), n = Math.Sin(s[4]);
                    double a = (dx * c + dy * n) / s[2], e = (dy * c - dx * n) / s[3];
                    double w = Math.Exp(-(a * a + e * e));
                    r += w * s[5]; g += w * s[6]; b += w * s[7]; total += w;
                }
                double cx = u - 0.5, cy = v - 0.5;
                double shade = 1.0 - vignette * Math.Pow(cx * cx + cy * cy, 1.5);
                int i = (gy * gw + gx) * 3;
                field[i] = b / total * shade; field[i + 1] = g / total * shade; field[i + 2] = r / total * shade;
            }
        }
        var noise = new Random(seed);
        var pixels = new byte[width * 3];
        using (var bmp = new Bitmap(width, height, PixelFormat.Format24bppRgb)) {
            var data = bmp.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.WriteOnly, bmp.PixelFormat);
            for (int y = 0; y < height; y++) {
                double fy = (double)y * (gh - 1) / (height - 1);
                int y0 = Math.Min((int)fy, gh - 2); double ty = fy - y0;
                for (int x = 0; x < width; x++) {
                    double fx = (double)x * (gw - 1) / (width - 1);
                    int x0 = Math.Min((int)fx, gw - 2); double tx = fx - x0;
                    int i = (y0 * gw + x0) * 3, j = i + gw * 3;
                    double g = (noise.NextDouble() - 0.5) * grain;
                    for (int k = 0; k < 3; k++) {
                        double top = field[i + k] + (field[i + 3 + k] - field[i + k]) * tx;
                        double low = field[j + k] + (field[j + 3 + k] - field[j + k]) * tx;
                        double value = top + (low - top) * ty + g;
                        pixels[x * 3 + k] = (byte)Math.Max(0, Math.Min(255, Math.Round(value)));
                    }
                }
                Marshal.Copy(pixels, 0, IntPtr.Add(data.Scan0, y * data.Stride), pixels.Length);
            }
            bmp.UnlockBits(data);
            var jpeg = Array.Find(ImageCodecInfo.GetImageEncoders(), c => c.MimeType == "image/jpeg");
            var options = new EncoderParameters(1);
            options.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 95L);
            using (var stream = new MemoryStream()) {
                bmp.Save(stream, jpeg, options);
                return stream.ToArray();
            }
        }
    }
}
'@

$rng = New-Object Random($Seed)
function Rand([double]$min = 0, [double]$max = 1) { $min + $rng.NextDouble() * ($max - $min) }

function ConvertFrom-Hsv([double]$h, [double]$s, [double]$v) {
    $h = (($h % 360) + 360) % 360
    $s = [Math]::Max(0.0, [Math]::Min(1.0, $s))   # 0.0 / 1.0: whole numbers would round $s and $v
    $v = [Math]::Max(0.0, [Math]::Min(1.0, $v))
    $c = $v * $s
    $x = $c * (1 - [Math]::Abs(($h / 60) % 2 - 1))
    $m = $v - $c
    $rgb = switch ([int][Math]::Floor($h / 60)) {
        0 { $c, $x, 0 } 1 { $x, $c, 0 } 2 { 0, $c, $x }
        3 { 0, $x, $c } 4 { $x, 0, $c } default { $c, 0, $x }
    }
    $rgb | ForEach-Object { ($_ + $m) * 255 }
}

function New-Spot($x, $y, $rx, $ry, $angle, $h, $s, $v) {
    , [double[]](@($x, $y, $rx, $ry, $angle) + (ConvertFrom-Hsv $h $s $v))
}

# ---------- what makes each wallpaper different ----------
$base = Rand 0 360
if ($Hue -ge 0) { $base = $Hue }

# colour scheme: hue offsets from the main colour
$schemes = @(
    @(0, 25, -30, 45, -50),        # close neighbours, calm
    @(0, -70, 75, -160, 60),       # wide, like the example
    @(0, 180, 20, 200, -25),       # two opposite colours
    @(0, 120, -120, 30, 150),      # three colours
    @(0, 50, 100, 150, -40)        # sweep across the colour wheel
)
$offsets = $schemes[$rng.Next($schemes.Count)]
$flip = if ((Rand) -lt 0.5) { -1 } else { 1 }
$richness = Rand 1.05 1.45
$light = Rand 0.85 1.02

$spots = New-Object Collections.ArrayList

# bright spots: random places, kept apart from each other
$placed = @()
$count = $rng.Next(3, 7)
for ($n = 0; $n -lt $count; $n++) {
    for ($try = 0; $try -lt 30; $try++) {
        $x = Rand 0.08 0.92; $y = Rand 0.05 0.95
        $near = $placed | Where-Object { [Math]::Sqrt([Math]::Pow(($_[0] - $x) * 1.78, 2) + [Math]::Pow($_[1] - $y, 2)) -lt 0.45 }
        if (-not $near) { break }
    }
    $placed += , @($x, $y)
    $size = Rand 0.22 0.52
    $stretch = Rand 0.6 1.8
    $h = $base + $flip * $offsets[$n % $offsets.Count] + (Rand -18 18)
    $value = if ($n -eq 0) { Rand 0.56 0.68 } else { Rand 0.44 0.62 }
    [void]$spots.Add((New-Spot $x $y ($size * $stretch) ($size / [Math]::Sqrt($stretch)) (Rand 0 3.14) $h ((Rand 0.25 0.62) * $richness) ($value * $light)))
}
# a muted patch that softens the transitions
[void]$spots.Add((New-Spot (Rand) (Rand) (Rand 0.25 0.45) (Rand 0.2 0.4) (Rand 0 3.14) ($base + (Rand 0 360)) (Rand 0.2 0.34) (Rand 0.36 0.46)))

# corners get colour of their own (a little deeper than the middle, never black)
$n = 0
foreach ($corner in @(@(0, 0), @(1, 0), @(0, 1), @(1, 1))) {
    $cx = $corner[0] + (Rand -0.12 0.12); $cy = $corner[1] + (Rand -0.12 0.12)
    $h = $base + $flip * $offsets[($count + $n) % $offsets.Count] + (Rand -25 25)
    [void]$spots.Add((New-Spot $cx $cy (Rand 0.34 0.56) (Rand 0.3 0.48) (Rand 0 3.14) $h ((Rand 0.35 0.6) * $richness) ((Rand 0.30 0.44) * $light)))
    $n++
}
$warp = [double[]]@((Rand 0.02 0.13), (Rand 2 7), (Rand 0 6.28), (Rand 2 7), (Rand 0 6.28))
$grain = Rand 2.5 7
$vignette = Rand 0.15 0.35

# the leading comma hands the bytes back as one array
, [SoftGradient]::Render(3840, 2160, [double[][]]$spots.ToArray(), $warp, $grain, $vignette, $Seed)
