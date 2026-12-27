#requires -Version 5.1
param([string]$SelfTestImage)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$engine = Join-Path $PSScriptRoot 'FondoSolar.ps1'
$app = Join-Path $env:LOCALAPPDATA 'FondoSolar'
$configFile = Join-Path $app 'config.json'
$locationFile = Join-Path $app 'location.json'
$stateFile = Join-Path $app 'state.json'
$installedEngine = Join-Path $app 'FondoSolar.ps1'
$defaultDayRelative = 'images\dia.jpg'
$defaultNightRelative = 'images\noche.jpg'
$taskName = 'FondoSolar-' + [Environment]::UserName
$script:Job = $null
$script:SavedSignature = $null
$script:TaskExists = $false
$script:GuiMutex = $null

if (-not $SelfTestImage) {
    $script:GuiMutex = [System.Threading.Mutex]::new($false, 'Local\FondoSolarGui')
    $ownsGui = $false
    try { $ownsGui = $script:GuiMutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $ownsGui = $true }
    if (-not $ownsGui) {
        $script:GuiMutex.Dispose()
        return
    }
}

function Test-WorkerRunning {
    try {
        $m = [System.Threading.Mutex]::OpenExisting('Local\FondoSolarWorker')
        try {
            $acquired = $false
            try { $acquired = $m.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $acquired = $true }
            if ($acquired) { $m.ReleaseMutex(); return $false }
            return $true
        } finally { $m.Dispose() }
    } catch { return $false }
}

function Test-WorkerPaused {
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
        try { return [bool](Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json).Paused } catch {}
    }
    return $false
}

function Test-EngineUpToDate {
    if (-not (Test-Path -LiteralPath $installedEngine -PathType Leaf)) { return $false }
    if ([IO.Path]::GetFullPath($engine) -eq [IO.Path]::GetFullPath($installedEngine)) { return $true }
    try {
        return (Get-FileHash -LiteralPath $engine -Algorithm SHA256).Hash -eq
               (Get-FileHash -LiteralPath $installedEngine -Algorithm SHA256).Hash
    } catch { return $false }
}

function New-Label([string]$text, [int]$x, [int]$y, [int]$w, [int]$h) {
    $c = [System.Windows.Forms.Label]::new()
    $c.Text = $text
    $c.SetBounds($x,$y,$w,$h)
    $c.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    return $c
}
function New-Button([string]$text, [int]$x, [int]$y, [int]$w, [int]$h) {
    $c = [System.Windows.Forms.Button]::new()
    $c.Text = $text
    $c.SetBounds($x,$y,$w,$h)
    return $c
}
function New-TextField([int]$x, [int]$y, [int]$w) {
    $c = [System.Windows.Forms.TextBox]::new()
    $c.SetBounds($x,$y,$w,25)
    return $c
}
function New-NumberField([int]$x, [int]$y, [int]$min, [int]$max, [int]$value) {
    $c = [System.Windows.Forms.NumericUpDown]::new()
    $c.SetBounds($x,$y,78,25)
    $c.Minimum = $min
    $c.Maximum = $max
    $c.Value = $value
    return $c
}
function New-Section([string]$text, [int]$y, [int]$h) {
    $c = [System.Windows.Forms.GroupBox]::new()
    $c.Text = $text
    $c.SetBounds(20,$y,720,$h)
    $c.Anchor = 'Top, Left, Right'
    return $c
}
function Show-Message([string]$text, [string]$title = 'FondoSolar') {
    [System.Windows.Forms.MessageBox]::Show($form,$text,$title,'OK','Information') | Out-Null
}
function Get-Coordinate([string]$text, [double]$min, [double]$max, [string]$name) {
    $value = 0.0
    $normalized = $text.Trim().Replace(',','.')
    $ok = [double]::TryParse($normalized, [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture, [ref]$value)
    if (-not $ok -or [double]::IsNaN($value) -or $value -lt $min -or $value -gt $max) {
        throw "$name debe estar entre $min y $max."
    }
    return $value.ToString('R',[Globalization.CultureInfo]::InvariantCulture)
}
function Get-Signature {
    $coords = if ($location.SelectedIndex -eq 2) { $lat.Text.Trim() + '|' + $lon.Text.Trim() } else { '' }
    return (@($day.Text.Trim(),$night.Text.Trim(),$location.SelectedIndex,$coords,
        [int]$interval.Value,[int]$duration.Value) -join '|')
}
function Update-LocationFields {
    $fixed = $location.SelectedIndex -eq 2
    $lat.Enabled = $fixed
    $lon.Enabled = $fixed
    $hint.Text = switch ($location.SelectedIndex) {
        0 { 'Windows consulta la ubicación del dispositivo. Puede requerir permiso de ubicación.' }
        1 { 'Se envía la IP pública a ipwho.is para estimar la ubicación cada 30 minutos.' }
        2 { 'Introduce grados decimales. Sur y oeste llevan signo negativo.' }
    }
}
function Resolve-ImageInput([string]$text) {
    $t = $text.Trim()
    if ([string]::IsNullOrWhiteSpace($t)) { return $null }
    if (-not [IO.Path]::IsPathRooted($t)) {
        $fromScript = Join-Path $PSScriptRoot $t
        if (Test-Path -LiteralPath $fromScript -PathType Leaf) {
            return (Resolve-Path -LiteralPath $fromScript).ProviderPath
        }
    }
    if (Test-Path -LiteralPath $t -PathType Leaf) {
        return (Resolve-Path -LiteralPath $t).ProviderPath
    }
    return $null
}
function Format-ImageInput([string]$resolvedPath, [string]$defaultRelative) {
    if ([string]::IsNullOrWhiteSpace($resolvedPath)) { return '' }
    $defaultFull = Join-Path $PSScriptRoot $defaultRelative
    if ((Test-Path -LiteralPath $defaultFull -PathType Leaf) -and
        ([IO.Path]::GetFullPath($resolvedPath) -ieq [IO.Path]::GetFullPath($defaultFull))) {
        return $defaultRelative
    }
    return $resolvedPath
}
function Set-DefaultImagesIfEmpty {
    if ([string]::IsNullOrWhiteSpace($day.Text) -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot $defaultDayRelative) -PathType Leaf)) {
        $day.Text = $defaultDayRelative
    }
    if ([string]::IsNullOrWhiteSpace($night.Text) -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot $defaultNightRelative) -PathType Leaf)) {
        $night.Text = $defaultNightRelative
    }
}
function Get-SettingsArguments {
    $d = Resolve-ImageInput $day.Text
    $n = Resolve-ImageInput $night.Text
    if (-not $d -or -not $n) {
        throw 'Selecciona dos archivos de imagen existentes.'
    }
    $argsList = @('-DayImage', $d,
        '-NightImage', $n,
        '-TransitionMinutes', ([int]$duration.Value).ToString(),
        '-IntervalSeconds', ([int]$interval.Value).ToString())
    switch ($location.SelectedIndex) {
        0 { $argsList += '-UseWindowsLocation' }
        1 { $argsList += '-UseIpLocation' }
        2 {
            $a = Get-Coordinate $lat.Text -90 90 'La latitud'
            $b = Get-Coordinate $lon.Text -180 180 'La longitud'
            $argsList += @('-Latitude',$a,'-Longitude',$b)
        }
        default { throw 'Elige una fuente de ubicación.' }
    }
    return $argsList
}
function Refresh-State([switch]$LoadSettings) {
    $script:TaskExists = $false
    if (Test-Path -LiteralPath $configFile -PathType Leaf) {
        if ($LoadSettings) {
            try {
                $cfg = Get-Content -LiteralPath $configFile -Raw | ConvertFrom-Json
                $day.Text = if ($cfg.DaySource -and (Test-Path -LiteralPath $cfg.DaySource -PathType Leaf)) {
                    Format-ImageInput $cfg.DaySource $defaultDayRelative
                } elseif (Test-Path -LiteralPath (Join-Path $app 'dia.png') -PathType Leaf) {
                    Join-Path $app 'dia.png'
                } elseif (Test-Path -LiteralPath (Join-Path $PSScriptRoot $defaultDayRelative) -PathType Leaf) {
                    $defaultDayRelative
                } else { '' }
                $night.Text = if ($cfg.NightSource -and (Test-Path -LiteralPath $cfg.NightSource -PathType Leaf)) {
                    Format-ImageInput $cfg.NightSource $defaultNightRelative
                } elseif (Test-Path -LiteralPath (Join-Path $app 'noche.png') -PathType Leaf) {
                    Join-Path $app 'noche.png'
                } elseif (Test-Path -LiteralPath (Join-Path $PSScriptRoot $defaultNightRelative) -PathType Leaf) {
                    $defaultNightRelative
                } else { '' }
                $location.SelectedIndex = switch ($cfg.LocationMode) { 'Ip' { 1 } 'Fixed' { 2 } default { 0 } }
                $interval.Value = [Math]::Max(15,[Math]::Min(3600,[int]$cfg.IntervalSeconds))
                $duration.Value = [Math]::Max(1,[Math]::Min(180,[int]$cfg.TransitionMinutes))
                if (Test-Path -LiteralPath $locationFile -PathType Leaf) {
                    $pos = Get-Content -LiteralPath $locationFile -Raw | ConvertFrom-Json
                    $lat.Text = ([double]$pos.Latitude).ToString('R',[Globalization.CultureInfo]::InvariantCulture)
                    $lon.Text = ([double]$pos.Longitude).ToString('R',[Globalization.CultureInfo]::InvariantCulture)
                }
                $script:SavedSignature = if ($cfg.DaySource -and $cfg.NightSource) { Get-Signature } else { $null }
            } catch { $script:SavedSignature = $null }
        }
        try {
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
            $script:TaskExists = [bool]$task
            $running = Test-WorkerRunning
            $paused = Test-WorkerPaused
            if ($task.State -eq 'Disabled') {
                $status.Text = 'Desactivado'
                $status.ForeColor = [System.Drawing.Color]::DimGray
            } elseif ($running -and $paused) {
                $status.Text = 'Pausado'
                $status.ForeColor = [System.Drawing.Color]::DarkGoldenrod
            } elseif ($running -or $task.State -eq 'Running') {
                $status.Text = 'Activo'
                $status.ForeColor = [System.Drawing.Color]::SeaGreen
            } else {
                $status.Text = 'Detenido'
                $status.ForeColor = [System.Drawing.Color]::DarkGoldenrod
            }
        } catch {
            $status.Text = 'Tarea no disponible'
            $status.ForeColor = [System.Drawing.Color]::DimGray
        }
    } else {
        $status.Text = 'Sin instalar'
        $status.ForeColor = [System.Drawing.Color]::DimGray
        if ($LoadSettings) {
            $script:SavedSignature = $null
            Set-DefaultImagesIfEmpty
        }
    }
    $pause.Enabled = $script:TaskExists
    $remove.Enabled = (Test-Path -LiteralPath $configFile -PathType Leaf) -or $script:TaskExists
}
function Quote-Argument([string]$value) {
    if ($value.Contains('"')) { throw 'Los argumentos no pueden contener comillas dobles.' }
    return '"' + $value + '"'
}
function Set-Busy([bool]$busy) {
    foreach ($c in @($images,$place,$timing,$activate,$pause,$remove,$preview,$simulate,$picker,$close)) {
        $c.Enabled = -not $busy
    }
    if (-not $busy) {
        Update-LocationFields
        $picker.Enabled = $simulate.Checked
        $pause.Enabled = $script:TaskExists
        $remove.Enabled = (Test-Path -LiteralPath $configFile -PathType Leaf) -or $script:TaskExists
    }
    $form.UseWaitCursor = $busy
}
function Start-Action([string]$kind, [string[]]$arguments, [string]$previewFile = '') {
    if ($script:Job) { return }
    if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) { throw 'Falta FondoSolar.ps1 en esta carpeta.' }
    $tokens = foreach ($arg in $arguments) {
        if ($arg -match '^-[A-Za-z]+$') { $arg } else { Quote-Argument $arg }
    }
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $psi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File ' +
        (Quote-Argument $engine) + ' ' + ($tokens -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        if (-not $proc.Start()) { throw 'No se pudo iniciar PowerShell.' }
        $script:Job = [pscustomobject]@{
            Process = $proc
            Out = $proc.StandardOutput.ReadToEndAsync()
            Err = $proc.StandardError.ReadToEndAsync()
            Kind = $kind
            PreviewFile = $previewFile
        }
        Set-Busy $true
        $status.Text = 'Procesando…'
        $status.ForeColor = [System.Drawing.Color]::DarkGoldenrod
        $timer.Start()
    } catch { $proc.Dispose(); throw }
}
function Show-Preview([string]$path) {
    $source = [System.Drawing.Image]::FromFile($path)
    try { $bitmap = [System.Drawing.Bitmap]::new($source) } finally { $source.Dispose() }
    $window = [System.Windows.Forms.Form]::new()
    $window.Text = 'Vista previa de FondoSolar'
    $window.StartPosition = 'CenterParent'
    $window.ClientSize = [System.Drawing.Size]::new(820,500)
    $box = [System.Windows.Forms.PictureBox]::new()
    $box.Dock = 'Fill'
    $box.SizeMode = 'Zoom'
    $box.BackColor = [System.Drawing.Color]::FromArgb(30,30,30)
    $box.Image = $bitmap
    $window.Controls.Add($box)
    try { $window.ShowDialog($form) | Out-Null }
    finally { $box.Image = $null; $bitmap.Dispose(); $window.Dispose() }
}

$form = [System.Windows.Forms.Form]::new()
$form.Text = 'FondoSolar'
$form.StartPosition = 'CenterScreen'
$form.ClientSize = [System.Drawing.Size]::new(760,525)
$form.MinimumSize = [System.Drawing.Size]::new(700,565)
$form.AutoScaleMode = 'Dpi'
$form.Font = [System.Drawing.Font]::new('Segoe UI',10)
$title = New-Label 'FondoSolar' 20 12 350 34
$title.Font = [System.Drawing.Font]::new('Segoe UI',19,[System.Drawing.FontStyle]::Bold)
$subtitle = New-Label 'Fondos de día y noche según la posición del Sol' 20 48 510 24
$subtitle.ForeColor = [System.Drawing.Color]::DimGray
$status = New-Label 'Sin instalar' 550 17 190 29
$status.TextAlign = 'MiddleRight'
$status.Anchor = 'Top, Right'
$form.Controls.AddRange(@($title,$subtitle,$status))

$images = New-Section 'Imágenes' 80 110
$day = New-TextField 96 24 516
$night = New-TextField 96 64 516
$day.Anchor = 'Top, Left, Right'
$night.Anchor = 'Top, Left, Right'
$browseDay = New-Button 'Buscar…' 624 22 82 28
$browseNight = New-Button 'Buscar…' 624 62 82 28
$browseDay.Anchor = 'Top, Right'
$browseNight.Anchor = 'Top, Right'
$images.Controls.AddRange(@((New-Label 'Día' 12 24 76 25),$day,$browseDay,
    (New-Label 'Noche' 12 64 76 25),$night,$browseNight))

$place = New-Section 'Ubicación' 198 130
$location = [System.Windows.Forms.ComboBox]::new()
$location.DropDownStyle = 'DropDownList'
$location.SetBounds(96,23,310,27)
$null = $location.Items.AddRange(@('Ubicación de Windows','IP aproximada (servicio externo)','Coordenadas fijas'))
$location.SelectedIndex = 0
$lat = New-TextField 96 61 125
$lon = New-TextField 330 61 125
$hint = New-Label '' 12 94 690 25
$hint.ForeColor = [System.Drawing.Color]::DimGray
$hint.Anchor = 'Top, Left, Right'
$place.Controls.AddRange(@((New-Label 'Fuente' 12 23 80 25),$location,
    (New-Label 'Latitud' 12 61 80 25),$lat,(New-Label 'Longitud' 238 61 88 25),$lon,$hint))

$timing = New-Section 'Transición' 336 78
$interval = New-NumberField 165 29 15 3600 60
$duration = New-NumberField 480 29 1 180 60
$timing.Controls.AddRange(@((New-Label 'Intervalo (seg.)' 12 29 150 25),$interval,
    (New-Label 'Duración (min.)' 320 29 156 25),$duration))

$simulate = [System.Windows.Forms.CheckBox]::new()
$simulate.Text = 'Simular hora'
$simulate.SetBounds(20,423,130,30)
$picker = [System.Windows.Forms.DateTimePicker]::new()
$picker.Format = 'Custom'
$picker.CustomFormat = 'dd/MM/yyyy HH:mm'
$picker.SetBounds(155,425,200,26)
$picker.Enabled = $false
$preview = New-Button 'Vista previa' 372 423 116 30
$activate = New-Button 'Activar / aplicar' 20 471 158 35
$pause = New-Button 'Desactivar' 188 471 112 35
$remove = New-Button 'Desinstalar' 310 471 120 35
$close = New-Button 'Cerrar' 632 471 108 35
$close.Anchor = 'Bottom, Right'
foreach ($c in @($simulate,$picker,$preview,$activate,$pause,$remove)) { $c.Anchor = 'Bottom, Left' }
$form.Controls.AddRange(@($images,$place,$timing,$simulate,$picker,$preview,$activate,$pause,$remove,$close))
$timer = [System.Windows.Forms.Timer]::new()
$timer.Interval = 250

$browseDay.Add_Click({
    $dialog = [System.Windows.Forms.OpenFileDialog]::new()
    $dialog.Filter = 'Imágenes|*.jpg;*.jpeg;*.png;*.bmp|Todos los archivos|*.*'
    try { if ($dialog.ShowDialog($form) -eq 'OK') { $day.Text = $dialog.FileName } }
    finally { $dialog.Dispose() }
})
$browseNight.Add_Click({
    $dialog = [System.Windows.Forms.OpenFileDialog]::new()
    $dialog.Filter = 'Imágenes|*.jpg;*.jpeg;*.png;*.bmp|Todos los archivos|*.*'
    try { if ($dialog.ShowDialog($form) -eq 'OK') { $night.Text = $dialog.FileName } }
    finally { $dialog.Dispose() }
})
$location.Add_SelectedIndexChanged({ Update-LocationFields })
$simulate.Add_CheckedChanged({ $picker.Enabled = $simulate.Checked })
$activate.Add_Click({
    try {
        $settings = @(Get-SettingsArguments)
        if ($script:TaskExists -and $script:SavedSignature -and (Get-Signature) -eq $script:SavedSignature -and (Test-EngineUpToDate)) {
            Start-Action 'Activate' @('-Enable')
        } else {
            Start-Action 'Install' (@('-Install') + $settings)
        }
    } catch { Show-Message $_.Exception.Message }
})
$pause.Add_Click({
    try { Start-Action 'Disable' @('-Disable') } catch { Show-Message $_.Exception.Message }
})
$remove.Add_Click({
    $answer = [System.Windows.Forms.MessageBox]::Show($form,
        'Se eliminarán la tarea y los archivos de FondoSolar. Se restaurará el fondo anterior si su archivo sigue disponible. En otro caso se solicitará el fondo predeterminado de Windows.',
        'Desinstalar FondoSolar','YesNo','Question')
    if ($answer -eq 'Yes') {
        try { Start-Action 'Uninstall' @('-Uninstall') } catch { Show-Message $_.Exception.Message }
    }
})
$preview.Add_Click({
    try {
        $settings = @(Get-SettingsArguments)
        $file = Join-Path ([IO.Path]::GetTempPath()) ('FondoSolar-vista-' + [guid]::NewGuid().ToString() + '.jpg')
        $arguments = @('-Preview') + $settings + @('-PreviewPath',$file)
        if ($simulate.Checked) {
            $arguments += @('-At',$picker.Value.ToString('yyyy-MM-ddTHH:mm:ss',[Globalization.CultureInfo]::InvariantCulture))
        }
        Start-Action 'Preview' $arguments $file
    } catch { Show-Message $_.Exception.Message }
})
$close.Add_Click({ $form.Close() })
$form.Add_Activated({
    if (-not $script:Job) { Refresh-State }
})
$form.Add_FormClosing({
    if ($script:Job) {
        $_.Cancel = $true
        Show-Message 'Espera a que termine la operación en curso.'
    }
})
$timer.Add_Tick({
    if (-not $script:Job -or -not $script:Job.Process.HasExited) { return }
    $timer.Stop()
    $job = $script:Job
    $script:Job = $null
    try {
        $exitCode = $job.Process.ExitCode
        $stdout = $job.Out.Result
        $stderr = $job.Err.Result
        Set-Busy $false
        if ($exitCode -ne 0) {
            Refresh-State
            $message = if ($stderr.Trim()) { $stderr.Trim() } else { $stdout.Trim() }
            Show-Message ("No se completó la operación.`n`n" + $message) 'FondoSolar'
        } elseif ($job.Kind -eq 'Preview') {
            Refresh-State
            Show-Preview $job.PreviewFile
        } elseif ($job.Kind -eq 'Uninstall') {
            $script:SavedSignature = $null
            Refresh-State
            Show-Message 'FondoSolar se ha desinstalado.'
        } elseif ($job.Kind -eq 'Install') {
            Refresh-State -LoadSettings
        } else {
            Refresh-State
        }
    } catch {
        Set-Busy $false
        Show-Message $_.Exception.Message
    } finally {
        $job.Process.Dispose()
        if ($job.PreviewFile -and (Test-Path -LiteralPath $job.PreviewFile)) {
            Remove-Item -LiteralPath $job.PreviewFile -Force -ErrorAction SilentlyContinue
        }
    }
})

Update-LocationFields
Refresh-State -LoadSettings
if ($SelfTestImage) {
    $form.StartPosition = 'Manual'
    $form.Location = [System.Drawing.Point]::new(-32000,-32000)
    $form.ShowInTaskbar = $false
    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
    $bitmap = [System.Drawing.Bitmap]::new($form.Width,$form.Height)
    try {
        $form.DrawToBitmap($bitmap, [System.Drawing.Rectangle]::new(0,0,$bitmap.Width,$bitmap.Height))
        $bitmap.Save($SelfTestImage,[System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose(); $form.Close(); $timer.Dispose(); $form.Dispose() }
    return
}
try { [System.Windows.Forms.Application]::Run($form) }
finally {
    $timer.Dispose()
    $form.Dispose()
    if ($script:GuiMutex) {
        try { $script:GuiMutex.ReleaseMutex() } catch {}
        $script:GuiMutex.Dispose()
    }
}
