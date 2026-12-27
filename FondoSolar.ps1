#requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Enable,
    [switch]$Disable,
    [switch]$Worker,
    [switch]$Status,
    [switch]$Once,
    [switch]$Preview,
    [string]$DayImage,
    [string]$NightImage,
    [Nullable[double]]$Latitude,
    [Nullable[double]]$Longitude,
    [switch]$UseWindowsLocation,
    [switch]$UseIpLocation,
    [ValidateRange(1,180)][int]$TransitionMinutes = 60,
    [ValidateRange(15,3600)][int]$IntervalSeconds = 60,
    [datetime]$At = [datetime]::MinValue,
    [string]$PreviewPath = '.\FondoSolar-vista.jpg'
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') {
    throw 'Ejecuta este script con Windows PowerShell 5.1 (powershell.exe).'
}
$app = Join-Path $env:LOCALAPPDATA 'FondoSolar'
$configPath = Join-Path $app 'config.json'
$locationPath = Join-Path $app 'location.json'
$statePath = Join-Path $app 'state.json'
$taskName = 'FondoSolar-' + [Environment]::UserName
$installedScript = Join-Path $app 'FondoSolar.ps1'
$installedGui = Join-Path $app 'FondoSolar-GUI.ps1'
$defaultDayRelative = 'images\dia.jpg'
$defaultNightRelative = 'images\noche.jpg'
$workerMutexName = 'Local\FondoSolarWorker'
$stopEventName = 'Local\FondoSolarWorkerStop'
$reloadEventName = 'Local\FondoSolarWorkerReload'

function Initialize-SolarTypes {
    if ('FondoSolar.Solar' -as [type]) { return }
    Add-Type -AssemblyName System.Drawing
    Add-Type -ReferencedAssemblies 'System.Drawing' -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;

namespace FondoSolar {
    public class SolarEvent {
        public DateTimeOffset Time;
        public bool Rising;
    }
    public class SolarState {
        public double Mix;
        public List<SolarEvent> Events;
    }
    public static class Solar {
        const double Rad = Math.PI / 180.0;
        const double Horizon = -0.833;
        static double Sin(double d) { return Math.Sin(d * Rad); }
        static double Cos(double d) { return Math.Cos(d * Rad); }
        static double Clamp(double x) { return Math.Max(0, Math.Min(1, x)); }
        static double Smooth(double x) { x = Clamp(x); return x * x * (3 - 2 * x); }

        // NOAA solar position equations. Geometric elevation of the solar center.
        public static double Elevation(DateTimeOffset time, double lat, double lon) {
            double jd = (time.UtcDateTime - new DateTime(2000,1,1,12,0,0,DateTimeKind.Utc)).TotalDays + 2451545.0;
            double t = (jd - 2451545.0) / 36525.0;
            double l = (280.46646 + t * (36000.76983 + t * 0.0003032)) % 360;
            double m = 357.52911 + t * (35999.05029 - 0.0001537 * t);
            double e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t);
            double c = Sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t))
                     + Sin(2 * m) * (0.019993 - 0.000101 * t) + Sin(3 * m) * 0.000289;
            double omega = 125.04 - 1934.136 * t;
            double apparent = l + c - 0.00569 - 0.00478 * Sin(omega);
            double obliq = 23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60
                           + 0.00256 * Cos(omega);
            double decl = Math.Asin(Sin(obliq) * Sin(apparent));
            double y = Math.Pow(Math.Tan(obliq * Rad / 2), 2);
            double eq = 4 / Rad * (y * Sin(2 * l) - 2 * e * Sin(m) + 4 * e * y * Sin(m) * Cos(2 * l)
                                - 0.5 * y * y * Sin(4 * l) - 1.25 * e * e * Sin(2 * m));
            DateTime utc = time.UtcDateTime;
            double minutes = utc.TimeOfDay.TotalMinutes;
            double ha = (minutes + eq + 4 * lon) / 4 - 180;
            double s = Sin(lat) * Math.Sin(decl) + Cos(lat) * Math.Cos(decl) * Cos(ha);
            return Math.Asin(Math.Max(-1, Math.Min(1, s))) / Rad;
        }

        public static List<SolarEvent> FindEvents(DateTimeOffset start, double lat, double lon) {
            var events = new List<SolarEvent>();
            DateTimeOffset a = start;
            double va = Elevation(a, lat, lon) - Horizon;
            // Find upcoming crossings across the next 36 hours.
            for (int i = 0; i < 1080; i++) {
                DateTimeOffset b = a.AddMinutes(2);
                double vb = Elevation(b, lat, lon) - Horizon;
                if ((va < 0 && vb >= 0) || (va >= 0 && vb < 0)) {
                    bool rising = vb > va;
                    DateTimeOffset lo = a, hi = b;
                    for (int j = 0; j < 24; j++) {
                        DateTimeOffset mid = lo.AddTicks((hi - lo).Ticks / 2);
                        bool above = Elevation(mid, lat, lon) >= Horizon;
                        if (above == rising) hi = mid; else lo = mid;
                    }
                    events.Add(new SolarEvent { Time = hi, Rising = rising });
                }
                a = b; va = vb;
            }
            return events;
        }

        public static SolarState StateFromEvents(DateTimeOffset now, double lat, double lon, int minutes, List<SolarEvent> events) {
            bool day = Elevation(now, lat, lon) >= Horizon;
            double mix = day ? 1 : 0;
            var upcoming = new List<SolarEvent>();
            var near = new List<SolarEvent>();
            if (events != null) {
                foreach (var ev in events) {
                    double diff = (ev.Time - now).TotalMinutes;
                    if (diff < 0) continue;
                    upcoming.Add(ev);
                    if (diff <= minutes) near.Add(ev);
                }
            }
            if (near.Count > 0) {
                double p = 1 - (near[0].Time - now).TotalMinutes / minutes;
                mix = near[0].Rising ? Smooth(p) : 1 - Smooth(p);
                // In very short polar days or nights, combine overlapping fades.
                for (int i = 1; i < near.Count; i++) {
                    p = 1 - (near[i].Time - now).TotalMinutes / minutes;
                    double m = near[i].Rising ? Smooth(p) : 1 - Smooth(p);
                    mix = near[0].Rising ? Math.Min(mix, m) : Math.Max(mix, m);
                }
            }
            return new SolarState { Mix = Clamp(mix), Events = upcoming };
        }

        public static SolarState State(DateTimeOffset now, double lat, double lon, int minutes) {
            var events = FindEvents(now, lat, lon);
            return StateFromEvents(now, lat, lon, minutes, events);
        }
    }

    public static class ImageOps {
        // Fast, low-memory row-by-row linear blend in-place when both bitmaps are 24bpp and same size.
        public static bool BlendFast24(Bitmap day, Bitmap night, double mix, string targetPath, long quality) {
            if (day.Width != night.Width || day.Height != night.Height ||
                day.PixelFormat != PixelFormat.Format24bppRgb ||
                night.PixelFormat != PixelFormat.Format24bppRgb) {
                return false;
            }
            int w = day.Width;
            int h = day.Height;
            int rowBytes = w * 3;
            int a = (int)Math.Round(Math.Max(0.0, Math.Min(1.0, mix)) * 256.0);
            int ia = 256 - a;
            var rect = new Rectangle(0, 0, w, h);
            BitmapData dData = day.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
            BitmapData nData = night.LockBits(rect, ImageLockMode.ReadWrite, PixelFormat.Format24bppRgb);
            try {
                byte[] rowD = new byte[rowBytes];
                byte[] rowN = new byte[rowBytes];
                for (int y = 0; y < h; y++) {
                    IntPtr pD = IntPtr.Add(dData.Scan0, y * dData.Stride);
                    IntPtr pN = IntPtr.Add(nData.Scan0, y * nData.Stride);
                    Marshal.Copy(pD, rowD, 0, rowBytes);
                    Marshal.Copy(pN, rowN, 0, rowBytes);
                    for (int i = 0; i < rowBytes; i++) {
                        rowN[i] = (byte)((rowN[i] * ia + rowD[i] * a + 128) >> 8);
                    }
                    Marshal.Copy(rowN, 0, pN, rowBytes);
                }
            } finally {
                night.UnlockBits(nData);
                day.UnlockBits(dData);
            }
            ImageCodecInfo jpegCodec = null;
            foreach (var c in ImageCodecInfo.GetImageEncoders()) {
                if (c.MimeType == "image/jpeg") { jpegCodec = c; break; }
            }
            using (var ep = new EncoderParameters(1)) {
                ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, quality);
                night.Save(targetPath, jpegCodec, ep);
            }
            return true;
        }
    }

    public static class Wallpaper {
        [DllImport("user32.dll", EntryPoint="SystemParametersInfoW", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool SetInfo(uint action, uint param, string value, uint flags);
        [DllImport("user32.dll", EntryPoint="SystemParametersInfoW", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool GetInfo(uint action, uint param, StringBuilder value, uint flags);
        public static string Get() {
            var b = new StringBuilder(32768);
            return GetInfo(0x73, (uint)b.Capacity, b, 0) ? b.ToString() : "";
        }
        public static void Set(string path) {
            if (!SetInfo(0x14, 0, path, 3)) throw new Win32Exception(Marshal.GetLastWin32Error());
        }
        public static void SetDefault() {
            if (!SetInfo(0x14, 0, null, 3)) throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }

    public static class ProcessHelper {
        [DllImport("kernel32.dll")]
        static extern IntPtr GetCurrentProcess();
        [DllImport("kernel32.dll", SetLastError=true)]
        static extern bool SetProcessWorkingSetSize(IntPtr proc, IntPtr min, IntPtr max);
        [DllImport("user32.dll", SetLastError=true)]
        public static extern bool DestroyIcon(IntPtr hIcon);
        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);

        public static void TrimMemory() {
            try {
                GC.Collect(GC.MaxGeneration, GCCollectionMode.Forced, true);
                GC.WaitForPendingFinalizers();
                GC.Collect(GC.MaxGeneration, GCCollectionMode.Forced, true);
                SetProcessWorkingSetSize(GetCurrentProcess(), (IntPtr)(-1), (IntPtr)(-1));
            } catch {}
        }
    }
}
'@
}

function Initialize-WorkerSignalsType {
    if ('FondoSolar.WorkerSignals' -as [type]) { return }
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -ReferencedAssemblies 'System.Windows.Forms' -TypeDefinition @'
using System;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace FondoSolar {
    // Bridges ThreadPool wait handles and OS power/time events onto the WinForms UI thread safely.
    public sealed class WorkerSignals : IDisposable {
        private readonly Control _invoker;
        private readonly RegisteredWaitHandle _stopReg;
        private readonly RegisteredWaitHandle _reloadReg;
        private int _disposed;

        public event EventHandler StopRequested;
        public event EventHandler ReloadRequested;
        public event EventHandler SystemWake;

        public WorkerSignals(Control invoker, EventWaitHandle stopEvent, EventWaitHandle reloadEvent) {
            _invoker = invoker;
            IntPtr _ = _invoker.Handle; // Ensure handle is created on UI thread.
            _stopReg = ThreadPool.RegisterWaitForSingleObject(stopEvent, OnStopSignaled, null, -1, true);
            _reloadReg = ThreadPool.RegisterWaitForSingleObject(reloadEvent, OnReloadSignaled, null, -1, false);
            SystemEvents.PowerModeChanged += OnPowerModeChanged;
            SystemEvents.TimeChanged += OnTimeChanged;
        }

        private void Dispatch(EventHandler handler) {
            if (Volatile.Read(ref _disposed) != 0 || handler == null) return;
            try {
                if (!_invoker.IsDisposed && _invoker.IsHandleCreated) {
                    _invoker.BeginInvoke(new Action(() => {
                        if (Volatile.Read(ref _disposed) == 0) {
                            handler(this, EventArgs.Empty);
                        }
                    }));
                }
            } catch {}
        }

        private void OnStopSignaled(object state, bool timedOut) {
            if (!timedOut) Dispatch(StopRequested);
        }

        private void OnReloadSignaled(object state, bool timedOut) {
            if (!timedOut) Dispatch(ReloadRequested);
        }

        private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e) {
            if (e.Mode == PowerModes.Resume) Dispatch(SystemWake);
        }

        private void OnTimeChanged(object sender, EventArgs e) {
            Dispatch(SystemWake);
        }

        public void Dispose() {
            if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
            try { SystemEvents.PowerModeChanged -= OnPowerModeChanged; } catch {}
            try { SystemEvents.TimeChanged -= OnTimeChanged; } catch {}
            try { if (_stopReg != null) _stopReg.Unregister(null); } catch {}
            try { if (_reloadReg != null) _reloadReg.Unregister(null); } catch {}
        }
    }
}
'@
}

function Get-WindowsPosition {
    # Windows location services may be unavailable to a desktop process.
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Devices.Geolocation.Geolocator,Windows,ContentType=WindowsRuntime]
    $resultType = [Windows.Devices.Geolocation.Geoposition,Windows,ContentType=WindowsRuntime]
    $locator = New-Object Windows.Devices.Geolocation.Geolocator
    $operation = $locator.GetGeopositionAsync([TimeSpan]::FromMinutes(15), [TimeSpan]::FromSeconds(10))
    $method = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and
        $_.GetGenericArguments().Count -eq 1 -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    if (-not $method) { throw 'No se pudo iniciar la consulta de ubicacion de Windows.' }
    $task = $method.MakeGenericMethod($resultType).Invoke($null, @($operation))
    if (-not $task.Wait(12000)) { throw 'Tiempo de espera agotado al consultar la ubicacion.' }
    $position = $task.Result.Coordinate.Point.Position
    [pscustomobject]@{ Latitude = [double]$position.Latitude; Longitude = [double]$position.Longitude }
}

function Get-IpPosition {
    # Only called when the user explicitly selects IP location at installation.
    $result = Invoke-RestMethod -Uri 'https://ipwho.is/?fields=success,latitude,longitude' -TimeoutSec 12 -UseBasicParsing
    if (-not $result.success -or $null -eq $result.latitude -or $null -eq $result.longitude) {
        throw 'El servicio de ubicacion por IP no respondio correctamente.'
    }
    [pscustomobject]@{ Latitude = [double]$result.latitude; Longitude = [double]$result.longitude }
}

function Assert-Coordinates($lat, $lon) {
    if ($null -eq $lat -or $null -eq $lon -or
        [double]::IsNaN([double]$lat) -or [double]::IsNaN([double]$lon) -or
        [double]$lat -lt -90 -or [double]$lat -gt 90 -or
        [double]$lon -lt -180 -or [double]$lon -gt 180) {
        throw 'Indica latitud entre -90 y 90 y longitud entre -180 y 180.'
    }
}

function Open-Picture([string]$path) {
    $source = [System.Drawing.Image]::FromFile($path)
    try {
        # Normalize the EXIF orientation of photographs.
        if ($source.PropertyIdList -contains 0x112) {
            $orientation = [BitConverter]::ToUInt16($source.GetPropertyItem(0x112).Value, 0)
            switch ($orientation) {
                2 { $source.RotateFlip([System.Drawing.RotateFlipType]::RotateNoneFlipX) }
                3 { $source.RotateFlip([System.Drawing.RotateFlipType]::Rotate180FlipNone) }
                4 { $source.RotateFlip([System.Drawing.RotateFlipType]::Rotate180FlipX) }
                5 { $source.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipX) }
                6 { $source.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone) }
                7 { $source.RotateFlip([System.Drawing.RotateFlipType]::Rotate270FlipX) }
                8 { $source.RotateFlip([System.Drawing.RotateFlipType]::Rotate270FlipNone) }
            }
        }
        if ($source.PixelFormat -eq [System.Drawing.Imaging.PixelFormat]::Format24bppRgb) {
            return [System.Drawing.Bitmap]::new($source)
        }
        $bmp = [System.Drawing.Bitmap]::new($source.Width, $source.Height, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            $g.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceCopy
            $g.DrawImage($source, 0, 0, $source.Width, $source.Height)
        } finally { $g.Dispose() }
        return $bmp
    } finally { $source.Dispose() }
}

function Draw-Cover($graphics, $picture, [int]$width, [int]$height, $attributes) {
    $scale = [Math]::Max($width / [double]$picture.Width, $height / [double]$picture.Height)
    $w = [int][Math]::Ceiling($picture.Width * $scale)
    $h = [int][Math]::Ceiling($picture.Height * $scale)
    $rect = [System.Drawing.Rectangle]::new([int](($width - $w) / 2), [int](($height - $h) / 2), $w, $h)
    $graphics.DrawImage($picture, $rect, 0, 0, $picture.Width, $picture.Height,
        [System.Drawing.GraphicsUnit]::Pixel, $attributes)
}

function Save-NormalizedPicture([string]$sourcePath, [string]$targetPath, [int]$targetWidth = 0, [int]$targetHeight = 0) {
    $picture = Open-Picture $sourcePath
    $canvas = $null; $g = $null
    try {
        if ($targetWidth -gt 0 -and $targetHeight -gt 0 -and
            ($picture.Width -ne $targetWidth -or $picture.Height -ne $targetHeight)) {
            $canvas = [System.Drawing.Bitmap]::new($targetWidth, $targetHeight, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $g = [System.Drawing.Graphics]::FromImage($canvas)
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            Draw-Cover $g $picture $targetWidth $targetHeight $null
            $canvas.Save($targetPath, [System.Drawing.Imaging.ImageFormat]::Png)
            return [pscustomobject]@{ Width = $targetWidth; Height = $targetHeight }
        }
        $picture.Save($targetPath, [System.Drawing.Imaging.ImageFormat]::Png)
        return [pscustomobject]@{ Width = $picture.Width; Height = $picture.Height }
    } finally {
        if ($g) { $g.Dispose() }
        if ($canvas) { $canvas.Dispose() }
        $picture.Dispose()
    }
}

function Render-Blend([string]$dayPath, [string]$nightPath, [double]$mix, [string]$targetPath) {
    $day = Open-Picture $dayPath
    $night = $null; $canvas = $null; $g = $null; $attrs = $null; $encoderParams = $null
    try {
        $night = Open-Picture $nightPath
        if ([FondoSolar.ImageOps]::BlendFast24($day, $night, $mix, $targetPath, 92)) {
            return
        }
        $canvas = [System.Drawing.Bitmap]::new($day.Width, $day.Height, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $g = [System.Drawing.Graphics]::FromImage($canvas)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        Draw-Cover $g $night $day.Width $day.Height $null
        if ($mix -gt 0) {
            $attrs = [System.Drawing.Imaging.ImageAttributes]::new()
            $matrix = [System.Drawing.Imaging.ColorMatrix]::new()
            $matrix.Matrix33 = [single][Math]::Min([double]1, $mix)
            $attrs.SetColorMatrix($matrix)
            Draw-Cover $g $day $day.Width $day.Height $attrs
        }
        $codec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() |
            Where-Object { $_.MimeType -eq 'image/jpeg' } | Select-Object -First 1
        $encoderParams = [System.Drawing.Imaging.EncoderParameters]::new(1)
        $encoderParams.Param[0] = [System.Drawing.Imaging.EncoderParameter]::new(
            [System.Drawing.Imaging.Encoder]::Quality, [long]92)
        $canvas.Save($targetPath, $codec, $encoderParams)
    } finally {
        if ($encoderParams) { $encoderParams.Dispose() }
        if ($attrs) { $attrs.Dispose() }
        if ($g) { $g.Dispose() }
        if ($canvas) { $canvas.Dispose() }
        if ($night) { $night.Dispose() }
        $day.Dispose()
    }
}

function Write-JsonFile($value, [string]$path) {
    $temp = $path + '.tmp'
    $json = $value | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($temp, $json, [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temp -Destination $path -Force
}

function Read-Config {
    if (-not (Test-Path -LiteralPath $configPath)) {
        throw 'No hay instalacion. Usa -Install con -DayImage y -NightImage.'
    }
    Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
}

function Read-WorkerState {
    if (Test-Path -LiteralPath $statePath -PathType Leaf) {
        try {
            $s = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
            return [pscustomobject]@{ Paused = [bool]$s.Paused }
        } catch {}
    }
    return [pscustomobject]@{ Paused = $false }
}

function Write-WorkerState([bool]$paused) {
    if (Test-Path -LiteralPath $app -PathType Container) {
        Write-JsonFile ([pscustomobject]@{ Paused = $paused }) $statePath
    }
}

function Get-SavedPosition {
    if (Test-Path -LiteralPath $locationPath) {
        Get-Content -LiteralPath $locationPath -Raw | ConvertFrom-Json
    }
}

function Get-FondoTask {
    try { Get-ScheduledTask -TaskName $taskName -ErrorAction Stop }
    catch {
        if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { throw }
    }
}

function Test-FondoWorkerRunning {
    try {
        $m = [System.Threading.Mutex]::OpenExisting($workerMutexName)
        try {
            $acquired = $false
            try { $acquired = $m.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $acquired = $true }
            if ($acquired) { $m.ReleaseMutex(); return $false }
            return $true
        } finally { $m.Dispose() }
    } catch [System.Threading.WaitHandleCannotBeOpenedException] {
        return $false
    } catch {
        return $false
    }
}

function Signal-FondoWorkerReload {
    try {
        $ev = [System.Threading.EventWaitHandle]::OpenExisting($reloadEventName)
        try { $ev.Set() | Out-Null; return $true }
        finally { $ev.Dispose() }
    } catch {
        return $false
    }
}

function Stop-FondoWorker {
    # Signal the running worker to dispose its tray icon cleanly (avoids ghost icons in Explorer).
    try {
        $ev = [System.Threading.EventWaitHandle]::OpenExisting($stopEventName)
        try { $ev.Set() | Out-Null }
        finally { $ev.Dispose() }
    } catch {}
    $deadline = [datetime]::UtcNow.AddSeconds(3)
    while ((Test-FondoWorkerRunning) -and [datetime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 100
    }
    $task = Get-FondoTask
    if ($task -and $task.State -eq 'Running') {
        try { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue } catch {}
    }
}

function Restore-PreviousWallpaper([switch]$ForRemoval) {
    $backup = Join-Path $app 'original.jpg'
    $originalPathFile = Join-Path $app 'original-path.txt'
    $original = if (Test-Path -LiteralPath $originalPathFile) {
        ([string](Get-Content -LiteralPath $originalPathFile -Raw)).Trim()
    }
    if ($ForRemoval) {
        # A wallpaper inside our folder cannot survive its removal. Windows also
        # rewrites its own TranscodedWallpaper file when the background changes.
        $stable = $false
        if ($original -and (Test-Path -LiteralPath $original -PathType Leaf)) {
            $full = [IO.Path]::GetFullPath($original)
            $appPrefix = [IO.Path]::GetFullPath($app).TrimEnd('\') + '\'
            $stable = -not $full.StartsWith($appPrefix, [StringComparison]::OrdinalIgnoreCase) -and
                $full -notmatch '\\Microsoft\\Windows\\Themes\\'
        }
        if ($stable) { [FondoSolar.Wallpaper]::Set($full) }
        else { [FondoSolar.Wallpaper]::SetDefault() }
    } elseif (Test-Path -LiteralPath $backup -PathType Leaf) {
        [FondoSolar.Wallpaper]::Set($backup)
    } elseif ($original -and (Test-Path -LiteralPath $original -PathType Leaf)) {
        [FondoSolar.Wallpaper]::Set($original)
    } else {
        [FondoSolar.Wallpaper]::SetDefault()
    }
}

function Update-Position($config, $cachedPosition = $null) {
    $saved = if ($cachedPosition) { $cachedPosition } else { Get-SavedPosition }
    if (-not $saved) { throw 'Faltan las coordenadas guardadas.' }
    if ($config.LocationMode -in @('Windows', 'Ip')) {
        $last = [datetime]::Parse($saved.CheckedUtc).ToUniversalTime()
        if (([datetime]::UtcNow - $last).TotalMinutes -ge 30 -and
            (-not $script:NextLocationAttempt -or [datetime]::UtcNow -ge $script:NextLocationAttempt)) {
            try {
                $p = if ($config.LocationMode -eq 'Ip') { Get-IpPosition } else { Get-WindowsPosition }
                Assert-Coordinates $p.Latitude $p.Longitude
                $saved = [pscustomobject]@{
                    Latitude = $p.Latitude; Longitude = $p.Longitude; CheckedUtc = [datetime]::UtcNow.ToString('o')
                }
                Write-JsonFile $saved $locationPath
                $script:NextLocationAttempt = $null
            } catch {
                # Keep the last known position and retry after five minutes.
                $script:NextLocationAttempt = [datetime]::UtcNow.AddMinutes(5)
            }
        }
    }
    Assert-Coordinates $saved.Latitude $saved.Longitude
    return $saved
}

function Resolve-ImagePath([string]$providedPath, [string]$defaultRelative) {
    if (-not [string]::IsNullOrWhiteSpace($providedPath)) {
        if (Test-Path -LiteralPath $providedPath -PathType Leaf) {
            return (Resolve-Path -LiteralPath $providedPath).ProviderPath
        }
        if (-not [IO.Path]::IsPathRooted($providedPath)) {
            $fromScript = Join-Path $PSScriptRoot $providedPath
            if (Test-Path -LiteralPath $fromScript -PathType Leaf) {
                return (Resolve-Path -LiteralPath $fromScript).ProviderPath
            }
        }
        throw "No se encontro la imagen: $providedPath"
    }
    $fallback = Join-Path $PSScriptRoot $defaultRelative
    if (Test-Path -LiteralPath $fallback -PathType Leaf) {
        return (Resolve-Path -LiteralPath $fallback).ProviderPath
    }
    return $null
}

function Install-FondoSolar {
    $dayPath = Resolve-ImagePath $DayImage $defaultDayRelative
    $nightPath = Resolve-ImagePath $NightImage $defaultNightRelative
    if (-not $dayPath -or -not $nightPath) {
        throw "Indica -DayImage y -NightImage (o incluye $defaultDayRelative y $defaultNightRelative junto al script)."
    }
    if ($UseWindowsLocation -and $UseIpLocation) { throw 'Elige una sola fuente de ubicacion automatica.' }
    if (($null -eq $Latitude) -ne ($null -eq $Longitude)) { throw 'Indica ambas coordenadas o ninguna.' }
    $mode = if ($UseIpLocation) { 'Ip' }
            elseif ($UseWindowsLocation -or $null -eq $Latitude) { 'Windows' }
            else { 'Fixed' }
    if ($null -ne $Latitude) {
        Assert-Coordinates $Latitude $Longitude
        $p = [pscustomobject]@{ Latitude = [double]$Latitude; Longitude = [double]$Longitude }
    } else {
        try {
            $p = if ($mode -eq 'Ip') { Get-IpPosition } else { Get-WindowsPosition }
            Assert-Coordinates $p.Latitude $p.Longitude
        } catch {
            throw 'No se obtuvo ubicacion. Prueba -UseIpLocation o indica -Latitude y -Longitude.'
        }
    }
    # Validate both images before stopping an existing installation.
    $d = Open-Picture $dayPath
    try { $n = Open-Picture $nightPath; $n.Dispose() } finally { $d.Dispose() }
    Stop-FondoWorker
    New-Item -ItemType Directory -Path $app -Force | Out-Null
    $cache = Join-Path $app 'cache'
    New-Item -ItemType Directory -Path $cache -Force | Out-Null
    # Stage images first, pre-matching night dimensions to day so runtime blending needs no scaling.
    $stage = Join-Path $app ([guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $stage | Out-Null
    try {
        $dims = Save-NormalizedPicture $dayPath (Join-Path $stage 'dia.png')
        $null = Save-NormalizedPicture $nightPath (Join-Path $stage 'noche.png') $dims.Width $dims.Height
        Move-Item -LiteralPath (Join-Path $stage 'dia.png') -Destination (Join-Path $app 'dia.png') -Force
        Move-Item -LiteralPath (Join-Path $stage 'noche.png') -Destination (Join-Path $app 'noche.png') -Force
    } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    $backup = Join-Path $app 'original.jpg'
    $originalPathFile = Join-Path $app 'original-path.txt'
    if (-not (Test-Path -LiteralPath $originalPathFile)) {
        # An older installation may already have a backup but no source path.
        $original = ''
        if (-not (Test-Path -LiteralPath $backup)) { $original = [FondoSolar.Wallpaper]::Get() }
        Set-Content -LiteralPath $originalPathFile -Value ([string]$original) -Encoding UTF8
    }
    if (-not (Test-Path -LiteralPath $backup)) {
        $original = ([string](Get-Content -LiteralPath $originalPathFile -Raw)).Trim()
        if ($original -and (Test-Path -LiteralPath $original -PathType Leaf)) {
            try {
                $img = Open-Picture $original
                try { $img.Save($backup, [System.Drawing.Imaging.ImageFormat]::Jpeg) }
                finally { $img.Dispose() }
            } catch { Write-Warning 'No se pudo guardar una copia del fondo anterior.' }
        }
    }
    if ([IO.Path]::GetFullPath($PSCommandPath) -ne [IO.Path]::GetFullPath($installedScript)) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $installedScript -Force
    }
    $sourceGui = Join-Path $PSScriptRoot 'FondoSolar-GUI.ps1'
    if ((Test-Path -LiteralPath $sourceGui -PathType Leaf) -and
        [IO.Path]::GetFullPath($sourceGui) -ne [IO.Path]::GetFullPath($installedGui)) {
        Copy-Item -LiteralPath $sourceGui -Destination $installedGui -Force
    }
    $config = [pscustomobject]@{
        LocationMode = $mode
        TransitionMinutes = $TransitionMinutes
        IntervalSeconds = $IntervalSeconds
        DaySource = $dayPath
        NightSource = $nightPath
    }
    Write-JsonFile $config $configPath
    Write-WorkerState $false
    $checked = if ($null -ne $Latitude -and $mode -ne 'Fixed') { [datetime]::UtcNow.AddMinutes(-30) } else { [datetime]::UtcNow }
    Write-JsonFile ([pscustomobject]@{
        Latitude = $p.Latitude; Longitude = $p.Longitude; CheckedUtc = $checked.ToString('o')
    }) $locationPath
    Render-Blend (Join-Path $app 'dia.png') (Join-Path $app 'noche.png') 1 (Join-Path $cache 'dia.jpg')
    Render-Blend (Join-Path $app 'dia.png') (Join-Path $app 'noche.png') 0 (Join-Path $cache 'noche.jpg')
    $exe = Join-Path $env:WINDIR 'System32\conhost.exe'
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '--headless "' + $psExe + '" -NoProfile -NonInteractive -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "' + $installedScript + '" -Worker'
    $action = New-ScheduledTaskAction -Execute $exe -Argument $arguments
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User ([Security.Principal.WindowsIdentity]::GetCurrent().Name)
    $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 3 -RestartInterval ([TimeSpan]::FromMinutes(1))
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Enable-ScheduledTask -TaskName $taskName | Out-Null
    Start-ScheduledTask -TaskName $taskName
    Write-Host "FondoSolar instalado e iniciado. Tarea: $taskName"
    Write-Host "Archivos: $app"
}

function Disable-FondoSolar {
    $task = Get-FondoTask
    if (-not $task) { throw 'FondoSolar no esta instalado.' }
    Disable-ScheduledTask -TaskName $taskName | Out-Null
    Stop-FondoWorker
    Restore-PreviousWallpaper
    Write-Host 'FondoSolar desactivado. Se conserva la configuracion.'
}

function Enable-FondoSolar {
    $null = Read-Config
    $task = Get-FondoTask
    if (-not $task) { throw 'No se encontro la tarea programada.' }
    Write-WorkerState $false
    Enable-ScheduledTask -TaskName $taskName | Out-Null
    if ((Test-FondoWorkerRunning) -and (Signal-FondoWorkerReload)) {
        Write-Host 'FondoSolar reanudado.'
        return
    }
    Start-ScheduledTask -TaskName $taskName
    Write-Host 'FondoSolar activado.'
}

function Uninstall-FondoSolar {
    $task = Get-FondoTask
    if (-not $task -and -not (Test-Path -LiteralPath $configPath) -and
        -not (Test-Path -LiteralPath (Join-Path $app 'original-path.txt'))) {
        throw 'No se encontro una instalacion de FondoSolar.'
    }
    if ($task) {
        Disable-ScheduledTask -TaskName $taskName | Out-Null
        Stop-FondoWorker
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    } else {
        Stop-FondoWorker
    }
    if ((Test-Path -LiteralPath $configPath) -or (Test-Path -LiteralPath (Join-Path $app 'original-path.txt'))) {
        Restore-PreviousWallpaper -ForRemoval
    }
    # Delete only files created by FondoSolar. Leave unrelated files untouched.
    $cache = Join-Path $app 'cache'
    foreach ($name in @('dia.jpg','noche.jpg','una-vez.jpg','mezcla-0.jpg','mezcla-1.jpg','mezcla-2.jpg')) {
        $file = Join-Path $cache $name
        if (Test-Path -LiteralPath $file -PathType Leaf) { Remove-Item -LiteralPath $file -Force }
    }
    if ((Test-Path -LiteralPath $cache -PathType Container) -and
        -not (Get-ChildItem -LiteralPath $cache -Force | Select-Object -First 1)) {
        Remove-Item -LiteralPath $cache -Force
    }
    foreach ($name in @('FondoSolar.ps1','FondoSolar-GUI.ps1','config.json','location.json','state.json',
            'config.json.tmp','location.json.tmp','state.json.tmp',
            'dia.png','noche.png','original.jpg','original-path.txt','errores.log')) {
        $file = Join-Path $app $name
        if (Test-Path -LiteralPath $file -PathType Leaf) { Remove-Item -LiteralPath $file -Force }
    }
    if ((Test-Path -LiteralPath $app -PathType Container) -and
        -not (Get-ChildItem -LiteralPath $app -Force | Select-Object -First 1)) {
        Remove-Item -LiteralPath $app -Force
    }
    Write-Host 'FondoSolar desinstalado. Los archivos ajenos al programa se conservan.'
}

function New-TrayIcon([bool]$paused) {
    $size = 32
    $bmp = [System.Drawing.Bitmap]::new($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hIcon = [IntPtr]::Zero
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $rect = [System.Drawing.Rectangle]::new(2, 2, $size - 4, $size - 4)
        if ($paused) {
            $bgBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 118, 124, 134))
            $pen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(255, 64, 68, 76), 1.6)
            $barBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::White)
            try {
                $g.FillEllipse($bgBrush, $rect)
                $g.DrawEllipse($pen, $rect)
                $g.FillRectangle($barBrush, 11, 10, 4, 12)
                $g.FillRectangle($barBrush, 17, 10, 4, 12)
            } finally { $bgBrush.Dispose(); $pen.Dispose(); $barBrush.Dispose() }
        } else {
            # Split sun (gold) and night (deep indigo) disc, clearly visible on light and dark taskbars.
            $dayBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 245, 176, 39))
            $nightBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 34, 58, 102))
            $starBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 232, 240, 255))
            $pen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(220, 42, 48, 60), 1.5)
            try {
                $g.FillPie($dayBrush, $rect, 135, 180)
                $g.FillPie($nightBrush, $rect, 315, 180)
                $g.FillEllipse($starBrush, 18, 17, 4, 4)
                $g.DrawEllipse($pen, $rect)
            } finally { $dayBrush.Dispose(); $nightBrush.Dispose(); $starBrush.Dispose(); $pen.Dispose() }
        }
        $hIcon = $bmp.GetHicon()
        $tempIcon = [System.Drawing.Icon]::FromHandle($hIcon)
        try { return [System.Drawing.Icon]$tempIcon.Clone() }
        finally { $tempIcon.Dispose() }
    } finally {
        if ($hIcon -ne [IntPtr]::Zero) { [FondoSolar.ProcessHelper]::DestroyIcon($hIcon) | Out-Null }
        $g.Dispose()
        $bmp.Dispose()
    }
}

function Set-TrayTooltip($notifyIcon, [string]$text) {
    if ($text.Length -gt 63) { $text = $text.Substring(0, 62) + [char]0x2026 }
    $notifyIcon.Text = $text
}

function Run-Worker {
    # Lower priority so background transitions never compete with Explorer or foreground apps.
    try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch {}
    $mutex = [System.Threading.Mutex]::new($false, $workerMutexName)
    $owns = $false
    try {
        try { $owns = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owns = $true }
        if (-not $owns) { return }

        Initialize-WorkerSignalsType
        [System.Windows.Forms.Application]::EnableVisualStyles()

        $stopEvent = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::ManualReset, $stopEventName)
        $reloadEvent = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::AutoReset, $reloadEventName)
        $stopEvent.Reset() | Out-Null
        $reloadEvent.Reset() | Out-Null

        $invoker = [System.Windows.Forms.Control]::new()
        $signals = [FondoSolar.WorkerSignals]::new($invoker, $stopEvent, $reloadEvent)
        $iconActive = New-TrayIcon $false
        $iconPaused = New-TrayIcon $true
        $boldFont = [System.Drawing.Font]::new('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)

        $menu = [System.Windows.Forms.ContextMenuStrip]::new()
        $itemStatus = [System.Windows.Forms.ToolStripMenuItem]::new('FondoSolar — Iniciando…')
        $itemStatus.Enabled = $false
        $itemStatus.Font = $boldFont
        $itemNext = [System.Windows.Forms.ToolStripMenuItem]::new('')
        $itemNext.Enabled = $false
        $itemNext.Visible = $false
        $sep1 = [System.Windows.Forms.ToolStripSeparator]::new()
        $itemToggle = [System.Windows.Forms.ToolStripMenuItem]::new('Pausar')
        $itemRefresh = [System.Windows.Forms.ToolStripMenuItem]::new('Actualizar fondo ahora')
        $itemConfig = [System.Windows.Forms.ToolStripMenuItem]::new('Abrir configuración…')
        $sep2 = [System.Windows.Forms.ToolStripSeparator]::new()
        $itemExit = [System.Windows.Forms.ToolStripMenuItem]::new('Salir')
        $menu.Items.AddRange([System.Windows.Forms.ToolStripItem[]]@(
            $itemStatus, $itemNext, $sep1, $itemToggle, $itemRefresh, $itemConfig, $sep2, $itemExit
        ))

        $notifyIcon = [System.Windows.Forms.NotifyIcon]::new()
        $notifyIcon.ContextMenuStrip = $menu
        $notifyIcon.Icon = $iconActive
        Set-TrayTooltip $notifyIcon 'FondoSolar — Iniciando…'

        $timer = [System.Windows.Forms.Timer]::new()
        $timer.Interval = 60000

        $ctx = [pscustomobject]@{
            Paused = (Read-WorkerState).Paused
            LastMix = -1.0
            BlendIndex = 0
            LastError = ''
            Config = $null
            ConfigMtime = [datetime]::MinValue
            Position = $null
            PositionMtime = [datetime]::MinValue
            Events = $null
            EventsLat = [double]::NaN
            EventsLon = [double]::NaN
            EventsStartUtc = [datetime]::MinValue
            TrimPending = $true
        }

        $updateTrayVisuals = {
            param([Nullable[double]]$mixValue, $nextEvent, [string]$errorMsg)
            if ($ctx.Paused) {
                $notifyIcon.Icon = $iconPaused
                $itemStatus.Text = 'Estado: Pausado'
                $itemNext.Visible = $false
                $itemToggle.Text = 'Reanudar'
                $itemRefresh.Enabled = $false
                Set-TrayTooltip $notifyIcon 'FondoSolar — Pausado (clic para reanudar)'
                return
            }
            $notifyIcon.Icon = $iconActive
            $itemToggle.Text = 'Pausar'
            $itemRefresh.Enabled = $true
            if ($errorMsg) {
                $itemStatus.Text = 'Estado: Error (ver errores.log)'
                $itemNext.Visible = $false
                Set-TrayTooltip $notifyIcon 'FondoSolar — Error (ver errores.log)'
                return
            }
            $pct = if ($null -ne $mixValue) { [int][Math]::Round([double]$mixValue * 100.0) } else { 0 }
            $itemStatus.Text = "Estado: Activo ($pct% día)"
            if ($nextEvent) {
                $lbl = if ($nextEvent.Rising) { 'Salida' } else { 'Puesta' }
                $hhmm = $nextEvent.Time.ToLocalTime().ToString('HH:mm')
                $itemNext.Text = "Próxima $($lbl.ToLowerInvariant()): $hhmm"
                $itemNext.Visible = $true
                Set-TrayTooltip $notifyIcon ("FondoSolar — Activo ($pct% día)`n$lbl`: $hhmm")
            } else {
                $itemNext.Visible = $false
                Set-TrayTooltip $notifyIcon "FondoSolar — Activo ($pct% día)"
            }
        }

        $loadCachedConfig = {
            if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
                throw 'No hay instalacion. Usa -Install con -DayImage y -NightImage.'
            }
            $mtime = [System.IO.File]::GetLastWriteTimeUtc($configPath)
            if ($null -eq $ctx.Config -or $mtime -ne $ctx.ConfigMtime) {
                $ctx.Config = Read-Config
                $ctx.ConfigMtime = $mtime
            }
            return $ctx.Config
        }

        $loadCachedPosition = {
            param($config)
            if (Test-Path -LiteralPath $locationPath -PathType Leaf) {
                $mtime = [System.IO.File]::GetLastWriteTimeUtc($locationPath)
                if ($null -eq $ctx.Position -or $mtime -ne $ctx.PositionMtime) {
                    $ctx.Position = Get-SavedPosition
                    $ctx.PositionMtime = $mtime
                }
            }
            $updated = Update-Position $config $ctx.Position
            $ctx.Position = $updated
            if (Test-Path -LiteralPath $locationPath -PathType Leaf) {
                $ctx.PositionMtime = [System.IO.File]::GetLastWriteTimeUtc($locationPath)
            }
            return $updated
        }

        $runTick = {
            param([bool]$forceApply, [bool]$invalidateSolar)
            $timer.Stop()
            if ($ctx.Paused) {
                & $updateTrayVisuals $null $null ''
                if ($ctx.TrimPending) {
                    [FondoSolar.ProcessHelper]::TrimMemory()
                    $ctx.TrimPending = $false
                }
                return
            }
            $nextIntervalSec = 60
            try {
                $config = & $loadCachedConfig
                $baseInterval = [Math]::Max(15, [Math]::Min(3600, [int]$config.IntervalSeconds))
                $transMinutes = [Math]::Max(1, [Math]::Min(180, [int]$config.TransitionMinutes))
                $p = & $loadCachedPosition $config
                $now = [DateTimeOffset]::Now
                $nowUtc = $now.UtcDateTime

                $needEvents = $invalidateSolar -or ($null -eq $ctx.Events) -or
                    ($ctx.EventsLat -ne $p.Latitude) -or ($ctx.EventsLon -ne $p.Longitude) -or
                    ($nowUtc -lt $ctx.EventsStartUtc) -or (($nowUtc - $ctx.EventsStartUtc).TotalHours -ge 24)
                if ($needEvents) {
                    $ctx.Events = [FondoSolar.Solar]::FindEvents($now, $p.Latitude, $p.Longitude)
                    $ctx.EventsLat = $p.Latitude
                    $ctx.EventsLon = $p.Longitude
                    $ctx.EventsStartUtc = $nowUtc
                }

                $state = [FondoSolar.Solar]::StateFromEvents($now, $p.Latitude, $p.Longitude, $transMinutes, $ctx.Events)
                # Quantize to 0.5% steps (200 levels) to avoid invisible sub-pixel wallpaper updates.
                $mix = if ($state.Mix -le 0.0) { 0.0 }
                       elseif ($state.Mix -ge 1.0) { 1.0 }
                       else { [Math]::Round($state.Mix * 200.0) / 200.0 }

                $didRender = $false
                if ($forceApply -or $mix -ne $ctx.LastMix) {
                    $cache = Join-Path $app 'cache'
                    if ($mix -eq 0.0) {
                        $file = Join-Path $cache 'noche.jpg'
                    } elseif ($mix -eq 1.0) {
                        $file = Join-Path $cache 'dia.jpg'
                    } else {
                        $ctx.BlendIndex = ($ctx.BlendIndex + 1) % 3
                        $file = Join-Path $cache ("mezcla-{0}.jpg" -f $ctx.BlendIndex)
                        Render-Blend (Join-Path $app 'dia.png') (Join-Path $app 'noche.png') $mix $file
                        $didRender = $true
                    }
                    [FondoSolar.Wallpaper]::Set($file)
                    $ctx.LastMix = $mix
                }

                $nextEv = if ($state.Events.Count -gt 0) { $state.Events[0] } else { $null }
                & $updateTrayVisuals $mix $nextEv ''
                $ctx.LastError = ''

                # Smart sleep: wake up at user interval during transitions, or sleep up to 5 min outside them.
                if ($mix -gt 0.0 -and $mix -lt 1.0) {
                    $nextIntervalSec = $baseInterval
                } elseif ($nextEv) {
                    $secsToStart = ($nextEv.Time.AddMinutes(-$transMinutes) - $now).TotalSeconds
                    if ($secsToStart -le ($baseInterval * 2)) {
                        $nextIntervalSec = $baseInterval
                    } else {
                        $idleCap = [Math]::Max(300, $baseInterval)
                        $nextIntervalSec = [int][Math]::Ceiling([Math]::Min($secsToStart - 5, $idleCap))
                        $nextIntervalSec = [Math]::Max($baseInterval, [Math]::Min(3600, $nextIntervalSec))
                    }
                } else {
                    $nextIntervalSec = [Math]::Max(300, $baseInterval)
                }

                if ($didRender -or $ctx.TrimPending) {
                    [FondoSolar.ProcessHelper]::TrimMemory()
                    $ctx.TrimPending = $false
                }
            } catch {
                $message = $_.Exception.Message
                if ($message -ne $ctx.LastError) {
                    try {
                        Add-Content -LiteralPath (Join-Path $app 'errores.log') -Encoding UTF8 -Value ("{0:o} {1}" -f [datetime]::Now, $message)
                    } catch {}
                    $ctx.LastError = $message
                }
                & $updateTrayVisuals $null $null $message
                $nextIntervalSec = 60
            }
            if (-not $ctx.Paused) {
                $timer.Interval = [Math]::Max(15, $nextIntervalSec) * 1000
                $timer.Start()
            }
        }

        $openConfig = {
            $guiPath = if (Test-Path -LiteralPath $installedGui -PathType Leaf) {
                $installedGui
            } else {
                Join-Path $PSScriptRoot 'FondoSolar-GUI.ps1'
            }
            if (-not (Test-Path -LiteralPath $guiPath -PathType Leaf)) { return }
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $psi.Arguments = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "' + $guiPath + '"'
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            try { [System.Diagnostics.Process]::Start($psi) | Out-Null } catch {}
        }

        $shutdownWorker = {
            $timer.Stop()
            $notifyIcon.Visible = $false
            [System.Windows.Forms.Application]::ExitThread()
        }

        $timer.Add_Tick({ & $runTick $false $false })
        $itemToggle.Add_Click({
            $ctx.Paused = -not $ctx.Paused
            try { Write-WorkerState $ctx.Paused } catch {}
            if ($ctx.Paused) {
                $timer.Stop()
                & $updateTrayVisuals $null $null ''
                [FondoSolar.ProcessHelper]::TrimMemory()
            } else {
                & $runTick $false $false
            }
        })
        $itemRefresh.Add_Click({
            if (-not $ctx.Paused) { & $runTick $true $true }
        })
        $itemConfig.Add_Click({ & $openConfig })
        $itemExit.Add_Click({ & $shutdownWorker })
        $notifyIcon.Add_MouseUp({
            param($sender, $e)
            if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
                [FondoSolar.ProcessHelper]::SetForegroundWindow($invoker.Handle) | Out-Null
                $menu.Show([System.Windows.Forms.Cursor]::Position)
                [FondoSolar.ProcessHelper]::SetForegroundWindow($menu.Handle) | Out-Null
            }
        })

        $signals.add_StopRequested({ & $shutdownWorker })
        $signals.add_ReloadRequested({
            $ctx.ConfigMtime = [datetime]::MinValue
            $ctx.PositionMtime = [datetime]::MinValue
            $ctx.Paused = (Read-WorkerState).Paused
            & $runTick $false $true
        })
        $signals.add_SystemWake({
            if (-not $ctx.Paused) { & $runTick $false $true }
        })

        $notifyIcon.Visible = $true
        try {
            & $runTick $false $true
            [System.Windows.Forms.Application]::Run()
        } finally {
            $timer.Stop()
            $notifyIcon.Visible = $false
            $signals.Dispose()
            $timer.Dispose()
            $notifyIcon.Dispose()
            $menu.Dispose()
            $boldFont.Dispose()
            $iconActive.Dispose()
            $iconPaused.Dispose()
            $invoker.Dispose()
            $stopEvent.Dispose()
            $reloadEvent.Dispose()
        }
    } finally {
        if ($owns) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

Initialize-SolarTypes
$modes = @($Install, $Uninstall, $Enable, $Disable, $Worker, $Status, $Once, $Preview | Where-Object { $_ }).Count
if ($modes -ne 1) { throw 'Elige un modo: -Install, -Uninstall, -Enable, -Disable, -Worker, -Status, -Once o -Preview.' }
if ($Install) { Install-FondoSolar; return }
if ($Uninstall) { Uninstall-FondoSolar; return }
if ($Enable) { Enable-FondoSolar; return }
if ($Disable) { Disable-FondoSolar; return }
if ($Worker) { Run-Worker; return }

$standalone = [bool]($DayImage -or $NightImage -or $null -ne $Latitude -or $null -ne $Longitude -or $UseIpLocation -or $UseWindowsLocation)
if ($standalone) {
    if ($UseIpLocation -and $UseWindowsLocation) { throw 'Elige una sola fuente de ubicacion.' }
    if ($null -eq $Latitude -and $null -eq $Longitude -and ($UseIpLocation -or $UseWindowsLocation)) {
        try { $p = if ($UseIpLocation) { Get-IpPosition } else { Get-WindowsPosition } }
        catch { throw 'No se obtuvo ubicacion. Prueba otra fuente o indica coordenadas fijas.' }
    } else {
        Assert-Coordinates $Latitude $Longitude
        $p = [pscustomobject]@{ Latitude = [double]$Latitude; Longitude = [double]$Longitude }
    }
    Assert-Coordinates $p.Latitude $p.Longitude
    if (-not $Status) {
        $dayPath = Resolve-ImagePath $DayImage $defaultDayRelative
        $nightPath = Resolve-ImagePath $NightImage $defaultNightRelative
        if (-not $dayPath -or -not $nightPath) { throw 'Indica ambas imagenes.' }
    } else {
        $dayPath = if ($DayImage) { Resolve-ImagePath $DayImage $defaultDayRelative }
        $nightPath = if ($NightImage) { Resolve-ImagePath $NightImage $defaultNightRelative }
    }
    $duration = $TransitionMinutes
} else {
    $config = Read-Config
    $p = Update-Position $config
    $dayPath = Join-Path $app 'dia.png'
    $nightPath = Join-Path $app 'noche.png'
    $duration = [int]$config.TransitionMinutes
}
$time = if ($At -eq [datetime]::MinValue) { [DateTimeOffset]::Now } else { [DateTimeOffset]::new($At) }
$state = [FondoSolar.Solar]::State($time, $p.Latitude, $p.Longitude, $duration)
if ($Status) {
    if (-not $standalone) {
        $workerState = Read-WorkerState
        $running = Test-FondoWorkerRunning
        $runLabel = if ($running -and $workerState.Paused) { 'Pausado' }
                    elseif ($running) { 'Activo' }
                    else { 'Detenido' }
        Write-Host ("Estado: {0}" -f $runLabel)
        Write-Host ("Ubicacion: {0}; ultima consulta correcta: {1}" -f $config.LocationMode, $p.CheckedUtc)
    }
    Write-Host ("Hora evaluada: {0}" -f $time.ToLocalTime().ToString('yyyy-MM-dd HH:mm zzz'))
    Write-Host ("Mezcla de dia: {0:P0}" -f $state.Mix)
    foreach ($ev in ($state.Events | Select-Object -First 4)) {
        $label = if ($ev.Rising) { 'Salida' } else { 'Puesta' }
        Write-Host ("{0}: {1}" -f $label, $ev.Time.ToLocalTime().ToString('yyyy-MM-dd HH:mm zzz'))
    }
    if ($state.Events.Count -eq 0) { Write-Host 'Sin salida o puesta en las proximas 36 horas.' }
    return
}
if ($Preview) {
    $out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PreviewPath)
    if ($out -eq $dayPath -or $out -eq $nightPath) { throw 'La vista previa debe usar un archivo distinto de las imagenes.' }
    Render-Blend $dayPath $nightPath $state.Mix $out
    Write-Host "Vista previa guardada en $out"
    return
}
if ($At -ne [datetime]::MinValue) { throw '-At solo se usa con -Preview o -Status.' }
if ($standalone) { throw 'Para aplicar el fondo usa primero -Install. Para probar usa -Preview.' }
$cache = Join-Path $app 'cache'
New-Item -ItemType Directory -Path $cache -Force | Out-Null
$file = Join-Path $cache 'una-vez.jpg'
Render-Blend $dayPath $nightPath $state.Mix $file
[FondoSolar.Wallpaper]::Set($file)
Write-Host 'Fondo aplicado una vez.'
