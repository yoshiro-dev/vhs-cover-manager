#requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Gui,
    [switch]$Consola
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:AppName = 'VHS COVER MANAGER'
$script:AppVersion = '2.2'
$script:ConfigWarning = $null
$script:LastSaveError = ''
$script:CancelRequested = $false

function Enable-NativeHelpers {
    try {
        Add-Type -Namespace Native -Name Dpi -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
        Add-Type -Namespace Native -Name Dwm -MemberDefinition '[System.Runtime.InteropServices.DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr hwnd, int attribute, ref int value, int size);'
        [void][Native.Dpi]::SetProcessDPIAware()
    } catch {
        $script:NativeUnavailable = $true
    }
}

$script:FactoryDefaults = [ordered]@{
    VideoDir             = 'C:\Users\yrian\OneDrive\Yoshiro\IMSS VIDEOS VHS'
    CoverDir             = 'C:\Users\yrian\OneDrive\Yoshiro\IMSS VIDEOS VHS\MINIATURAS'
    OutputDir            = 'C:\Users\yrian\OneDrive\Yoshiro\IMSS VIDEOS VHS\PROCESADOS'
    FFmpeg               = 'ffmpeg'
    FFprobe              = 'ffprobe'
    OutputSuffix         = '_PORTADA'
    Overwrite            = $false
    AutoOpen             = $true
    ConfirmBeforeProcess = $true
    AutoLoadVideos       = $true
    Theme                = 'Auto'
    FontSize             = 10
    StartMode            = 'Console'
}

$script:MetadataFields = [ordered]@{
    title = 'Título'; description = 'Descripción'; comment = 'Comentario'; date = 'Fecha'; year = 'Año'; genre = 'Género'
    artist = 'Artista'; album = 'Álbum'; album_artist = 'Artista del álbum'; composer = 'Compositor'; publisher = 'Editorial'
    copyright = 'Copyright'; track = 'Pista'; disc = 'Disco'; synopsis = 'Sinopsis'; show = 'Serie'
    season_number = 'Temporada'; episode_id = 'Episodio'; keywords = 'Palabras clave'
}

$script:ThemeNames = [ordered]@{ Auto = 'Automático (según Windows)'; Light = 'Claro'; Dark = 'Oscuro' }
$script:StartModeNames = [ordered]@{ Console = 'Consola'; Gui = 'Interfaz gráfica' }

function Get-Property($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { return $Object[$Name] }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function ConvertTo-Bool($Value, [bool]$Fallback) {
    if ($Value -is [bool]) { return $Value }
    $text = "$Value".Trim()
    if ($text -match '^(yes|true|1|s|si|sí)$') { return $true }
    if ($text -match '^(no|false|0|n)$') { return $false }
    return $Fallback
}

function New-Settings($Source) {
    $result = [ordered]@{}
    foreach ($key in $script:FactoryDefaults.Keys) { $result[$key] = $script:FactoryDefaults[$key] }
    if ($null -ne $Source) {
        foreach ($key in @($result.Keys)) {
            $value = Get-Property $Source $key
            if ($null -eq $value) { continue }
            $default = $script:FactoryDefaults[$key]
            if ($default -is [bool]) {
                $result[$key] = ConvertTo-Bool $value $default
            } elseif ($default -is [int]) {
                $number = 0
                if ([int]::TryParse("$value", [ref]$number)) { $result[$key] = $number }
            } else {
                $result[$key] = ([string]$value).Trim()
            }
        }
    }
    if ($result['Theme'] -notin 'Auto', 'Light', 'Dark') { $result['Theme'] = 'Auto' }
    if ($result['StartMode'] -notin 'Console', 'Gui') { $result['StartMode'] = 'Console' }
    $result['FontSize'] = [Math]::Min(14, [Math]::Max(9, [int]$result['FontSize']))
    $result['OutputSuffix'] = $result['OutputSuffix'] -replace '[\\/:*?"<>|]', ''
    return $result
}

function Test-SettingsEqual($First, $Second) {
    return (($First | ConvertTo-Json -Compress) -eq ($Second | ConvertTo-Json -Compress))
}

function Get-SettingsProblems($Settings) {
    $problems = @()
    if ([string]::IsNullOrWhiteSpace($Settings['OutputDir'])) { $problems += 'La carpeta de salida no puede estar vacía.' }
    if ([string]::IsNullOrWhiteSpace($Settings['FFmpeg'])) { $problems += 'Indica la ruta o el nombre de FFmpeg.' }
    if ([string]::IsNullOrWhiteSpace($Settings['FFprobe'])) { $problems += 'Indica la ruta o el nombre de FFprobe.' }
    return $problems
}

function Test-Folder([string]$Path) {
    return ((-not [string]::IsNullOrWhiteSpace($Path)) -and (Test-Path -LiteralPath $Path -PathType Container))
}

function Test-File([string]$Path) {
    return ((-not [string]::IsNullOrWhiteSpace($Path)) -and (Test-Path -LiteralPath $Path -PathType Leaf))
}

function Test-DirectoryWritable([string]$Path) {
    try {
        $probe = Join-Path $Path ('.write_' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($probe, '')
        Remove-Item -LiteralPath $probe -Force
        return $true
    } catch {
        return $false
    }
}

function Resolve-ConfigPath {
    $local = Join-Path $PSScriptRoot 'VHS_CONFIG.json'
    if ((Test-File $local) -or (Test-DirectoryWritable $PSScriptRoot)) { return $local }
    $folder = Join-Path $env:APPDATA 'VHS_COVER_MANAGER'
    [void](New-Item -ItemType Directory -Path $folder -Force)
    return (Join-Path $folder 'VHS_CONFIG.json')
}

function Read-ConfigFile {
    $state = @{ Remember = $true; Saved = $null; UserDefaults = $null }
    if (-not (Test-File $script:ConfigPath)) { return $state }
    try {
        $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -eq $raw) { return $state }
        if ($raw.PSObject.Properties['Settings']) { $settings = $raw.Settings } else { $settings = $raw }
        if ($null -ne $settings) { $state.Saved = New-Settings $settings }
        $userDefaults = Get-Property $raw 'UserDefaults'
        if ($null -ne $userDefaults) { $state.UserDefaults = New-Settings $userDefaults }
        $remember = Get-Property $raw 'RememberSettings'
        if ($null -ne $remember) { $state.Remember = ConvertTo-Bool $remember $true }
    } catch {
        $script:ConfigWarning = 'El archivo de configuración no es válido; se usarán los valores predeterminados.'
    }
    return $state
}

function Get-StartupSettings {
    if ($script:Store.Remember -and $script:Store.Saved) { return (New-Settings $script:Store.Saved) }
    if ($script:Store.UserDefaults) { return (New-Settings $script:Store.UserDefaults) }
    return (New-Settings $null)
}

function Save-Config {
    $payload = [ordered]@{
        Version          = $script:AppVersion
        RememberSettings = [bool]$script:Store.Remember
        Settings         = $script:Store.Saved
        UserDefaults     = $script:Store.UserDefaults
    }
    try {
        $payload | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8
        return $true
    } catch {
        $script:LastSaveError = $_.Exception.Message
        return $false
    }
}

function Save-Settings {
    if ($script:Store.Remember) { $script:Store.Saved = New-Settings $script:Cfg }
    return (Save-Config)
}

function Find-Tool([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name)) { return $null }
    if (Test-File $Name) { return (Resolve-Path -LiteralPath $Name).Path }
    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    return $null
}

function Resolve-Tool([string]$Name) {
    $path = Find-Tool $Name
    if (-not $path) { throw "No se encontró '$Name'. Instálalo o configura su ruta." }
    return $path
}

function Find-ToolAutomatically([string]$Name) {
    $found = Find-Tool $Name
    if ($found) { return $found }
    $file = "$Name.exe"
    $folders = @(
        $PSScriptRoot,
        (Join-Path $PSScriptRoot 'ffmpeg\bin'),
        'C:\ffmpeg\bin',
        (Join-Path $env:ProgramFiles 'ffmpeg\bin'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links')
    )
    foreach ($folder in $folders) {
        $candidate = Join-Path $folder $file
        if (Test-File $candidate) { return $candidate }
    }
    $packages = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Folder $packages) {
        $match = Get-ChildItem -LiteralPath $packages -Filter $file -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($match) { return $match.FullName }
    }
    return $null
}

function Get-Files([string]$Directory, [string]$Filter) {
    if (-not (Test-Folder $Directory)) { return @() }
    return @(Get-ChildItem -LiteralPath $Directory -Filter $Filter -File | Sort-Object Name)
}

function Get-OutputPath([string]$InputPath, [string]$OutputDir, [string]$Suffix = $null) {
    if (-not (Test-Folder $OutputDir)) { [void](New-Item -ItemType Directory -Path $OutputDir -Force) }
    $stem = [IO.Path]::GetFileNameWithoutExtension($InputPath)
    $suffix = if ($PSBoundParameters.ContainsKey('Suffix')) { $Suffix } else { $script:Cfg['OutputSuffix'] }
    $destination = Join-Path $OutputDir ($stem + $suffix + '.mp4')
    $isOriginal = $destination -ieq $InputPath
    if ($isOriginal -or ((-not $script:Cfg['Overwrite']) -and (Test-Path -LiteralPath $destination))) {
        $counter = 1
        do {
            $destination = Join-Path $OutputDir ('{0}{1}_{2}.mp4' -f $stem, $suffix, $counter)
            $counter++
        } while ((Test-Path -LiteralPath $destination) -or ($destination -ieq $InputPath))
    }
    return $destination
}

function Get-CoverArguments([string]$Video, [string]$Cover, [string]$Destination, [bool]$Force, [switch]$ShowStats) {
    $overwrite = if ($Force) { '-y' } else { '-n' }
    $stats = if ($ShowStats) { '-stats' } else { '-nostats' }
    return @(
        '-hide_banner', '-nostdin', '-loglevel', 'warning', $stats, $overwrite,
        '-i', $Video, '-i', $Cover,
        '-map', '0', '-map', '1:0', '-c', 'copy', '-c:v:1', 'png',
        '-disposition:v:1', 'attached_pic',
        '-metadata:s:v:1', 'title=Cover', '-metadata:s:v:1', 'comment=Cover (front)',
        $Destination
    )
}

function ConvertTo-QuotedArgument([string]$Value) {
    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Invoke-FFmpegHidden([string]$Executable, [string[]]$Arguments) {
    $errorFile = Join-Path ([IO.Path]::GetTempPath()) ('vhs_' + [guid]::NewGuid().ToString('N') + '.log')
    $argumentLine = ($Arguments | ForEach-Object { ConvertTo-QuotedArgument $_ }) -join ' '
    $process = Start-Process -FilePath $Executable -ArgumentList $argumentLine -WindowStyle Hidden -RedirectStandardError $errorFile -PassThru
    $null = $process.Handle
    while (-not $process.HasExited) {
        [System.Windows.Forms.Application]::DoEvents()
        if ($script:CancelRequested) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            break
        }
        Start-Sleep -Milliseconds 60
    }
    $process.WaitForExit()
    $output = ''
    if (Test-File $errorFile) {
        $output = [string](Get-Content -LiteralPath $errorFile -Raw -ErrorAction SilentlyContinue)
        Remove-Item -LiteralPath $errorFile -Force -ErrorAction SilentlyContinue
    }
    return [pscustomobject]@{
        ExitCode  = $process.ExitCode
        Output    = $output.Trim()
        Cancelled = [bool]$script:CancelRequested
    }
}

function Get-MediaInfo([string]$Path) {
    $executable = Resolve-Tool $script:Cfg['FFprobe']
    $raw = & $executable -v error -show_format -show_streams -of json $Path 2>&1
    if ($LASTEXITCODE -ne 0) { throw ($raw | Out-String) }
    return ($raw | Out-String | ConvertFrom-Json)
}

function Pause-Console { Write-Host ''; [void](Read-Host 'Presiona ENTER para continuar') }

function Header {
    Clear-Host
    Write-Host ''
    Write-Host '  ================================================================' -ForegroundColor DarkGreen
    Write-Host "                     VHS COVER MANAGER $script:AppVersion" -ForegroundColor Green
    Write-Host '                            YOSHIRO' -ForegroundColor Green
    Write-Host '  ================================================================' -ForegroundColor DarkGreen
}

function Format-YesNo([bool]$Value) {
    if ($Value) { return 'SÍ' }
    return 'NO'
}

function Read-YesNo([string]$Prompt, [bool]$Current) {
    $answer = Read-Host "$Prompt (S/N, ENTER conserva)"
    if ($answer -match '^[Ss]') { return $true }
    if ($answer -match '^[Nn]') { return $false }
    return $Current
}

function Read-Choice([string]$Title, $Options, [string]$Current) {
    Write-Host ''
    Write-Host $Title -ForegroundColor Cyan
    $keys = @($Options.Keys)
    for ($i = 0; $i -lt $keys.Count; $i++) {
        $mark = if ($keys[$i] -eq $Current) { ' (actual)' } else { '' }
        Write-Host ('  [{0}] {1}{2}' -f ($i + 1), $Options[$keys[$i]], $mark)
    }
    $answer = (Read-Host 'Selecciona (ENTER conserva)').Trim()
    if ($answer -match '^\d+$' -and [int]$answer -ge 1 -and [int]$answer -le $keys.Count) { return $keys[[int]$answer - 1] }
    return $Current
}

function Browse-File([string]$Title, [string]$Filter, [string]$Initial) {
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = $Title
    $dialog.Filter = $Filter
    $dialog.Multiselect = $false
    if (Test-Folder $Initial) { $dialog.InitialDirectory = $Initial }
    $result = $null
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $result = $dialog.FileName }
    $dialog.Dispose()
    return $result
}

function Browse-Folder([string]$Title, [string]$Initial) {
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Title
    $dialog.ShowNewFolderButton = $true
    if (Test-Folder $Initial) { $dialog.SelectedPath = $Initial }
    $result = $null
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $result = $dialog.SelectedPath }
    $dialog.Dispose()
    return $result
}

function Read-ExistingPath([string]$Prompt, [string]$Filter, [string]$Initial) {
    while ($true) {
        Write-Host ''
        Write-Host '[1] Escribir/pegar ruta completa' -ForegroundColor Cyan
        Write-Host '[2] Abrir explorador de archivos' -ForegroundColor Cyan
        Write-Host '[0] Cancelar' -ForegroundColor DarkGray
        $choice = Read-Host $Prompt
        if ($choice -eq '0') { return $null }
        if ($choice -eq '2') { $path = Browse-File $Prompt $Filter $Initial }
        elseif ($choice -eq '1') { $path = (Read-Host 'Ruta completa').Trim('"').Trim() }
        else { Write-Host 'Opción no válida.' -ForegroundColor Yellow; continue }
        if (-not $path) { continue }
        if (Test-File $path) { return (Resolve-Path -LiteralPath $path).Path }
        Write-Host "No se encontró el archivo: $path" -ForegroundColor Red
    }
}

function Select-FromFolder([string]$Kind, [string]$Folder, [string]$Pattern, [string]$Filter) {
    $files = @(Get-Files $Folder $Pattern)
    Write-Host ''
    Write-Host "  $Kind disponibles en: $Folder" -ForegroundColor Green
    if ($files.Count -eq 0) { Write-Host '  No se encontraron archivos en esa carpeta.' -ForegroundColor Yellow }
    for ($i = 0; $i -lt $files.Count; $i++) {
        Write-Host ('  [{0}] {1}' -f ($i + 1), $files[$i].Name)
    }
    Write-Host '  [R] Escribir/pegar otra ruta'
    Write-Host '  [E] Explorar archivos'
    Write-Host '  [0] Cancelar'
    while ($true) {
        $selection = (Read-Host 'Selecciona').Trim()
        if ($selection -eq '0') { return $null }
        if ($selection -match '^[Rr]$') { return Read-ExistingPath "Ruta de $Kind" $Filter $Folder }
        if ($selection -match '^[Ee]$') { return Read-ExistingPath "Seleccionar $Kind" $Filter $Folder }
        if ($selection -match '^\d+$' -and [int]$selection -ge 1 -and [int]$selection -le $files.Count) { return $files[[int]$selection - 1].FullName }
        Write-Host 'Selección no válida.' -ForegroundColor Yellow
    }
}

function Select-Video { Select-FromFolder 'VIDEOS MP4' $script:Cfg['VideoDir'] '*.mp4' 'Videos MP4 (*.mp4)|*.mp4|Todos (*.*)|*.*' }
function Select-Cover { Select-FromFolder 'PORTADAS PNG' $script:Cfg['CoverDir'] '*.png' 'Imágenes PNG (*.png)|*.png|Todos (*.*)|*.*' }

function Open-OutputFolder([string]$Folder) {
    if (Test-Folder $Folder) { Start-Process explorer.exe -ArgumentList ('"{0}"' -f $Folder) }
}

function Invoke-Cover([string]$Video, [string]$Cover) {
    $executable = Resolve-Tool $script:Cfg['FFmpeg']
    $destination = Get-OutputPath $Video $script:Cfg['OutputDir']
    Write-Host "ORIGEN : $Video"
    Write-Host "PORTADA: $Cover"
    Write-Host "SALIDA : $destination"
    $arguments = Get-CoverArguments $Video $Cover $destination ([bool]$script:Cfg['Overwrite']) -ShowStats
    & $executable @arguments
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg falló al procesar: $Video" }
    Write-Host "PORTADA INSERTADA: $destination" -ForegroundColor Green
}

function Manage-Videos {
    Header
    Write-Host '  ADMINISTRAR VIDEOS' -ForegroundColor Green
    $files = Get-Files $script:Cfg['VideoDir'] '*.mp4'
    if (-not $files.Count) { Write-Host "No hay MP4 en $($script:Cfg['VideoDir'])" -ForegroundColor Yellow }
    else { $i = 0; foreach ($f in $files) { $i++; Write-Host ('[{0}] {1} ({2:N1} MB)' -f $i, $f.Name, ($f.Length / 1MB)) } }
    Pause-Console
}

function Manage-Covers {
    Header
    Write-Host '  ADMINISTRAR PORTADAS' -ForegroundColor Green
    $files = Get-Files $script:Cfg['CoverDir'] '*.png'
    if (-not $files.Count) { Write-Host "No hay PNG en $($script:Cfg['CoverDir'])" -ForegroundColor Yellow }
    else { $i = 0; foreach ($f in $files) { $i++; Write-Host ('[{0}] {1} ({2:N1} KB)' -f $i, $f.Name, ($f.Length / 1KB)) } }
    Pause-Console
}

function Process-One {
    Header
    Write-Host '  INSERTAR PORTADA EN VIDEO' -ForegroundColor Green
    $video = Select-Video; if (-not $video) { return }
    $cover = Select-Cover; if (-not $cover) { return }
    Write-Host ''
    if ((Read-Host 'Confirmar procesamiento (S/N)') -notmatch '^[Ss]$') { return }
    try { Invoke-Cover $video $cover } catch { Write-Host $_.Exception.Message -ForegroundColor Red }
    if ($script:Cfg['AutoOpen']) { Open-OutputFolder $script:Cfg['OutputDir'] }
    Pause-Console
}

function Process-Batch {
    Header
    Write-Host '  PROCESAMIENTO POR LOTES' -ForegroundColor Green
    Write-Host 'Se aplicará una misma portada a todos los MP4 de la carpeta configurada.'
    $cover = Select-Cover; if (-not $cover) { return }
    $videos = Get-Files $script:Cfg['VideoDir'] '*.mp4'
    if (-not $videos.Count) { Write-Host 'No hay MP4 para procesar.' -ForegroundColor Yellow; Pause-Console; return }
    Write-Host "Videos encontrados: $($videos.Count)"
    if ((Read-Host '¿Continuar? (S/N)') -notmatch '^[Ss]$') { return }
    $ok = 0; $skipped = 0; $failed = 0; $i = 0
    foreach ($video in $videos) {
        $i++
        Write-Host "`n[$i/$($videos.Count)] $($video.Name)" -ForegroundColor Cyan
        $expected = Join-Path $script:Cfg['OutputDir'] ($video.BaseName + $script:Cfg['OutputSuffix'] + '.mp4')
        if ((-not $script:Cfg['Overwrite']) -and (Test-Path -LiteralPath $expected)) {
            Write-Host 'OMITIDO: ya existe.' -ForegroundColor Yellow
            $skipped++
            continue
        }
        try { Invoke-Cover $video.FullName $cover; $ok++ } catch { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red; $failed++ }
    }
    Write-Host "`nRESUMEN: encontrados=$($videos.Count) | procesados=$ok | omitidos=$skipped | errores=$failed" -ForegroundColor Green
    if ($script:Cfg['AutoOpen']) { Open-OutputFolder $script:Cfg['OutputDir'] }
    Pause-Console
}

function Show-ConfigResult([bool]$Saved) {
    if (-not $Saved) {
        Write-Host "No se pudo guardar la configuración: $script:LastSaveError" -ForegroundColor Red
    } elseif ($script:Store.Remember) {
        Write-Host 'Configuración guardada; se cargará la próxima vez.' -ForegroundColor Green
    } else {
        Write-Host 'Configuración aplicada solo para esta sesión (no se recordará).' -ForegroundColor Yellow
    }
}

function Edit-Config {
    while ($true) {
        Header
        Write-Host '  CONFIGURACIÓN' -ForegroundColor Green
        Write-Host ''
        Write-Host '  RUTAS' -ForegroundColor Cyan
        Write-Host "  [1] Carpeta de videos MP4 : $($script:Cfg['VideoDir'])"
        Write-Host "  [2] Carpeta de portadas   : $($script:Cfg['CoverDir'])"
        Write-Host "  [3] Carpeta de salida     : $($script:Cfg['OutputDir'])"
        Write-Host "  [4] Ejecutable FFmpeg     : $($script:Cfg['FFmpeg'])"
        Write-Host "  [5] Ejecutable FFprobe    : $($script:Cfg['FFprobe'])"
        Write-Host ''
        Write-Host '  SALIDA' -ForegroundColor Cyan
        Write-Host "  [6] Sufijo de salida      : $($script:Cfg['OutputSuffix'])"
        Write-Host "  [7] Sobrescribir          : $(Format-YesNo $script:Cfg['Overwrite'])"
        Write-Host "  [8] Abrir salida al final : $(Format-YesNo $script:Cfg['AutoOpen'])"
        Write-Host ''
        Write-Host '  INTERFAZ' -ForegroundColor Cyan
        Write-Host "  [9] Tema (interfaz gráfica): $($script:ThemeNames[$script:Cfg['Theme']])"
        Write-Host "  [A] Al iniciar abrir       : $($script:StartModeNames[$script:Cfg['StartMode']])"
        Write-Host ''
        Write-Host '  GUARDADO Y PREDETERMINADOS' -ForegroundColor Cyan
        Write-Host "  [B] Recordar configuración la próxima vez: $(Format-YesNo $script:Store.Remember)"
        Write-Host '  [G] Guardar configuración ahora'
        Write-Host '  [P] Guardar valores actuales como MIS predeterminados'
        Write-Host '  [M] Cargar mis predeterminados'
        Write-Host '  [D] Restaurar valores de fábrica'
        Write-Host ''
        Write-Host '  [0] Volver (guarda según la opción [B])'
        $option = Read-Host 'Selecciona'
        switch -Regex ($option) {
            '^1$' { $v = Browse-Folder 'Selecciona carpeta de videos MP4' $script:Cfg['VideoDir']; if ($v) { $script:Cfg['VideoDir'] = $v } }
            '^2$' { $v = Browse-Folder 'Selecciona carpeta de portadas PNG' $script:Cfg['CoverDir']; if ($v) { $script:Cfg['CoverDir'] = $v } }
            '^3$' { $v = Browse-Folder 'Selecciona carpeta de salida' $script:Cfg['OutputDir']; if ($v) { $script:Cfg['OutputDir'] = $v } }
            '^4$' {
                $v = (Read-Host 'Ruta de FFmpeg, nombre en PATH o A para detectar').Trim('"')
                if ($v -ieq 'A') { $v = Find-ToolAutomatically 'ffmpeg'; if (-not $v) { Write-Host 'No se encontró FFmpeg.' -ForegroundColor Red; Pause-Console } }
                if ($v) { $script:Cfg['FFmpeg'] = $v }
            }
            '^5$' {
                $v = (Read-Host 'Ruta de FFprobe, nombre en PATH o A para detectar').Trim('"')
                if ($v -ieq 'A') { $v = Find-ToolAutomatically 'ffprobe'; if (-not $v) { Write-Host 'No se encontró FFprobe.' -ForegroundColor Red; Pause-Console } }
                if ($v) { $script:Cfg['FFprobe'] = $v }
            }
            '^6$' {
                $v = Read-Host 'Sufijo (ej. _PORTADA)'
                if ($v) { $script:Cfg['OutputSuffix'] = $v -replace '[\\/:*?"<>|]', '' }
            }
            '^7$' { $script:Cfg['Overwrite'] = Read-YesNo 'Sobrescribir archivos existentes' $script:Cfg['Overwrite'] }
            '^8$' { $script:Cfg['AutoOpen'] = Read-YesNo 'Abrir carpeta al terminar' $script:Cfg['AutoOpen'] }
            '^9$' { $script:Cfg['Theme'] = Read-Choice 'Tema de la interfaz gráfica' $script:ThemeNames $script:Cfg['Theme'] }
            '^[Aa]$' { $script:Cfg['StartMode'] = Read-Choice 'Al iniciar el programa abrir' $script:StartModeNames $script:Cfg['StartMode'] }
            '^[Bb]$' { $script:Store.Remember = Read-YesNo 'Recordar la configuración la próxima vez' $script:Store.Remember }
            '^[Gg]$' { Show-ConfigResult (Save-Settings); Pause-Console }
            '^[Pp]$' {
                $script:Store.UserDefaults = New-Settings $script:Cfg
                if (Save-Config) { Write-Host 'Listo: estos valores son ahora tus predeterminados.' -ForegroundColor Green }
                else { Write-Host "No se pudo guardar: $script:LastSaveError" -ForegroundColor Red }
                Pause-Console
            }
            '^[Mm]$' {
                if ($script:Store.UserDefaults) { $script:Cfg = New-Settings $script:Store.UserDefaults; Write-Host 'Predeterminados propios cargados.' -ForegroundColor Green }
                else { Write-Host 'Aún no has guardado predeterminados propios (usa [P]).' -ForegroundColor Yellow }
                Pause-Console
            }
            '^[Dd]$' { $script:Cfg = New-Settings $null; Write-Host 'Valores de fábrica restaurados.' -ForegroundColor Yellow; Pause-Console }
            '^0$' { Show-ConfigResult (Save-Settings); Start-Sleep -Milliseconds 900; return }
            default { Write-Host 'Opción no válida.' -ForegroundColor Yellow; Start-Sleep -Milliseconds 700 }
        }
    }
}

function Check-FFmpeg {
    Header
    Write-Host '  DIAGNÓSTICO DE HERRAMIENTAS' -ForegroundColor Green
    foreach ($toolName in @('FFmpeg', 'FFprobe')) {
        try {
            $executable = Resolve-Tool $script:Cfg[$toolName]
            $line = & $executable -version 2>&1 | Select-Object -First 1
            Write-Host "$toolName : $line" -ForegroundColor Green
        } catch {
            Write-Host "$toolName : $($_.Exception.Message)" -ForegroundColor Red
        }
    }
    Pause-Console
}

function Read-Metadata {
    Header
    Write-Host '  CONSULTAR METADATOS' -ForegroundColor Green
    $video = Select-Video; if (-not $video) { return }
    try {
        $data = Get-MediaInfo $video
        Write-Host "`nARCHIVO: $video" -ForegroundColor Cyan
        Write-Host "`nDATOS DEL CONTENEDOR"
        $data.format | Format-List format_name, duration, size, bit_rate, tags | Out-Host
        Write-Host 'STREAMS'
        foreach ($stream in $data.streams) { $stream | Format-List index, codec_type, codec_name, width, height, r_frame_rate, channels, sample_rate, tags | Out-Host }
    } catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
    }
    Pause-Console
}

function Get-EditableTags([string]$Path) {
    $data = Get-MediaInfo $Path
    $current = @{}
    if ($data.format.tags) { foreach ($p in $data.format.tags.PSObject.Properties) { $current[$p.Name] = [string]$p.Value } }
    $tags = @{}
    foreach ($field in $script:MetadataFields.Keys) {
        $old = ''
        foreach ($k in $current.Keys) { if ($k -ieq $field) { $old = $current[$k] } }
        $value = Read-Host "$field [$old] (ENTER conserva)"
        if ([string]::IsNullOrWhiteSpace($value)) { $value = $old }
        if (-not [string]::IsNullOrWhiteSpace($value)) { $tags[$field] = $value }
    }
    return $tags
}

function Save-Metadata([string]$Path, [hashtable]$Tags) {
    $executable = Resolve-Tool $script:Cfg['FFmpeg']
    $destination = Get-OutputPath $Path $script:Cfg['OutputDir'] '_META'
    $overwrite = if ($script:Cfg['Overwrite']) { '-y' } else { '-n' }
    $arguments = @('-hide_banner', $overwrite, '-i', $Path, '-map', '0', '-c', 'copy')
    foreach ($key in $Tags.Keys) {
        if (-not [string]::IsNullOrWhiteSpace([string]$Tags[$key])) { $arguments += @('-metadata', ("$key=$($Tags[$key])")) }
    }
    $arguments += $destination
    & $executable @arguments
    if ($LASTEXITCODE -ne 0) { throw 'FFmpeg no pudo guardar los metadatos.' }
    Write-Host "Metadatos guardados en una copia: $destination" -ForegroundColor Green
}

function New-Prompt([string]$Path) {
    $data = Get-MediaInfo $Path
    $streams = @($data.streams | ForEach-Object {
            [ordered]@{ tipo = $_.codec_type; codec = $_.codec_name; ancho = $_.width; alto = $_.height; fps = $_.r_frame_rate; canales = $_.channels; sample_rate = $_.sample_rate }
        })
    $technical = [ordered]@{
        archivo           = [IO.Path]::GetFileName($Path)
        formato           = $data.format.format_name
        duracion_segundos = $data.format.duration
        tamano_bytes      = $data.format.size
        bitrate           = $data.format.bit_rate
        streams           = $streams
    }
    $json = $technical | ConvertTo-Json -Depth 8
    return @"
Genera una propuesta de metadatos para este archivo audiovisual. No inventes datos; deja vacíos los campos que no puedas determinar. Separa hechos confirmados de inferencias.

DATOS TÉCNICOS DETECTADOS:
$json

Devuelve únicamente JSON válido con estas claves:
{
"title":"","description":"","comment":"","date":"","year":"","genre":"",
"artist":"","album":"","album_artist":"","composer":"","publisher":"",
"copyright":"","track":"","disc":"","synopsis":"","show":"",
"season_number":"","episode_id":"","keywords":""
}
Usa español. En keywords separa términos con punto y coma. No incluyas Markdown.
"@
}

function Metadata-Menu {
    while ($true) {
        Header
        Write-Host '  HERRAMIENTAS DE METADATOS' -ForegroundColor Green
        Write-Host '[1] Consultar metadatos y datos técnicos'
        Write-Host '[2] Editar metadatos de un archivo (campo por campo)'
        Write-Host '[3] Generar prompt completo para ChatGPT'
        Write-Host '[4] Aplicar JSON de metadatos devuelto por ChatGPT'
        Write-Host '[0] Volver'
        switch (Read-Host 'Selecciona') {
            '1' { Read-Metadata }
            '2' {
                $video = Select-Video; if (-not $video) { continue }
                try { $tags = Get-EditableTags $video; Save-Metadata $video $tags } catch { Write-Host $_.Exception.Message -ForegroundColor Red }
                Pause-Console
            }
            '3' {
                $video = Select-Video; if (-not $video) { continue }
                try {
                    $prompt = New-Prompt $video
                    $prompt | Set-Clipboard
                    Write-Host "`nPROMPT GENERADO Y COPIADO AL PORTAPAPELES:`n" -ForegroundColor Green
                    Write-Host $prompt
                } catch { Write-Host $_.Exception.Message -ForegroundColor Red }
                Pause-Console
            }
            '4' {
                $video = Select-Video; if (-not $video) { continue }
                Write-Host 'Pega el JSON en una sola línea o escribe una ruta a un archivo .json.'
                $inputText = Read-Host 'JSON o ruta'
                try {
                    if (Test-File $inputText) { $inputText = Get-Content -LiteralPath $inputText -Raw -Encoding UTF8 }
                    $object = $inputText | ConvertFrom-Json
                    $tags = @{}
                    foreach ($p in $object.PSObject.Properties) { if ($null -ne $p.Value) { $tags[$p.Name] = [string]$p.Value } }
                    if (-not $tags.Count) { throw 'No hay campos de metadatos.' }
                    Save-Metadata $video $tags
                } catch {
                    Write-Host "No se pudo aplicar el JSON: $($_.Exception.Message)" -ForegroundColor Red
                }
                Pause-Console
            }
            '0' { return }
            default { Write-Host 'Opción no válida.' -ForegroundColor Yellow; Start-Sleep -Milliseconds 600 }
        }
    }
}

function About {
    Header
    Write-Host "VHS COVER MANAGER $script:AppVersion"
    Write-Host 'Consola interactiva + interfaz gráfica + FFmpeg + FFprobe.'
    Write-Host 'Insertar portadas (individual y por lotes), metadatos, configuración persistente,'
    Write-Host 'predeterminados propios, tema claro/oscuro y conservación de originales.'
    Write-Host ''
    Write-Host "Archivo de configuración: $script:ConfigPath" -ForegroundColor DarkGray
    Pause-Console
}

function Start-Console {
    while ($true) {
        Header
        Write-Host '  [1] Administrar videos'
        Write-Host '  [2] Administrar portadas'
        Write-Host '  [3] Insertar portada en video'
        Write-Host '  [4] Procesamiento por lotes'
        Write-Host ''
        Write-Host '  [5] Configuración'
        Write-Host '  [6] Comprobar FFmpeg / FFprobe'
        Write-Host '  [7] Información del programa'
        Write-Host '  [8] Herramientas de metadatos'
        Write-Host '  [9] Abrir interfaz gráfica'
        Write-Host ''
        Write-Host '  [0] Salir'
        Write-Host ''
        Write-Host "  Videos  : $($script:Cfg['VideoDir'])" -ForegroundColor DarkGray
        Write-Host "  Portadas: $($script:Cfg['CoverDir'])" -ForegroundColor DarkGray
        Write-Host "  Salida  : $($script:Cfg['OutputDir'])" -ForegroundColor DarkGray
        switch (Read-Host 'Selecciona una opción') {
            '1' { Manage-Videos }
            '2' { Manage-Covers }
            '3' { Process-One }
            '4' { Process-Batch }
            '5' { Edit-Config }
            '6' { Check-FFmpeg }
            '7' { About }
            '8' { Metadata-Menu }
            '9' { Start-GuiSafely }
            '0' { return }
            default { Write-Host 'Opción no válida.' -ForegroundColor Yellow; Start-Sleep -Milliseconds 700 }
        }
    }
}

function New-Color([int]$Red, [int]$Green, [int]$Blue) {
    return [System.Drawing.Color]::FromArgb($Red, $Green, $Blue)
}

function Get-EffectiveTheme([string]$Setting) {
    if ($Setting -eq 'Light' -or $Setting -eq 'Dark') { return $Setting }
    $key = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction SilentlyContinue
    if ($key -and $key.AppsUseLightTheme -eq 0) { return 'Dark' }
    return 'Light'
}

function Get-Palette([string]$Setting) {
    if ([System.Windows.Forms.SystemInformation]::HighContrast) {
        $colors = [System.Drawing.SystemColors]
        return @{
            Name = 'HighContrast'; Window = $colors::Window; Surface = $colors::Control; Input = $colors::Window
            Text = $colors::WindowText; Muted = $colors::WindowText; Accent = $colors::Highlight; AccentText = $colors::HighlightText
            Border = $colors::WindowText; Focus = $colors::WindowText; Danger = $colors::WindowText
            Success = $colors::WindowText; Warning = $colors::WindowText
        }
    }
    if ((Get-EffectiveTheme $Setting) -eq 'Dark') {
        return @{
            Name = 'Dark'; Window = (New-Color 24 28 26); Surface = (New-Color 34 41 38); Input = (New-Color 15 19 17)
            Text = (New-Color 238 243 240); Muted = (New-Color 172 185 177); Accent = (New-Color 120 224 155)
            AccentText = (New-Color 10 18 13); Border = (New-Color 112 128 119); Focus = (New-Color 255 255 255)
            Danger = (New-Color 255 150 140); Success = (New-Color 125 226 160); Warning = (New-Color 255 214 120)
        }
    }
    return @{
        Name = 'Light'; Window = (New-Color 243 246 244); Surface = (New-Color 255 255 255); Input = (New-Color 255 255 255)
        Text = (New-Color 22 30 26); Muted = (New-Color 68 82 74); Accent = (New-Color 18 106 58)
        AccentText = (New-Color 255 255 255); Border = (New-Color 110 124 116); Focus = (New-Color 0 0 0)
        Danger = (New-Color 176 0 32); Success = (New-Color 16 100 48); Warning = (New-Color 138 84 0)
    }
}

function Get-StatusColor([string]$Kind) {
    switch ($Kind) {
        'ok' { return $script:Palette.Success }
        'error' { return $script:Palette.Danger }
        'warn' { return $script:Palette.Warning }
        default { return $script:Palette.Muted }
    }
}

function Set-StatusText([System.Windows.Forms.Label]$Label, [string]$Kind, [string]$Text) {
    $Label.Tag = "status:$Kind"
    $Label.Text = $Text
    $Label.ForeColor = Get-StatusColor $Kind
}

function Set-ButtonBorder([System.Windows.Forms.Button]$Button, [bool]$Focused) {
    $isNav = ([string]$Button.Tag).StartsWith('nav')
    if ($Focused) {
        $Button.FlatAppearance.BorderSize = 3
        $Button.FlatAppearance.BorderColor = $script:Palette.Focus
    } else {
        $Button.FlatAppearance.BorderSize = if ($isNav) { 0 } else { 1 }
        $Button.FlatAppearance.BorderColor = $script:Palette.Border
    }
}

function Set-ControlTheme([System.Windows.Forms.Control]$Control, [hashtable]$Palette) {
    $role = [string]$Control.Tag
    $type = $Control.GetType().Name
    $form = $script:Ui.Form
    if ($type -eq 'Button') {
        $Control.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        if ($role -eq 'primary' -or $role -eq 'nav-active') {
            $Control.BackColor = $Palette.Accent
            $Control.ForeColor = $Palette.AccentText
        } else {
            $Control.BackColor = $Palette.Surface
            $Control.ForeColor = $Palette.Text
        }
        if ($role -eq 'nav-active') {
            $Control.Font = New-Object System.Drawing.Font($form.Font, [System.Drawing.FontStyle]::Bold)
        } else {
            $Control.Font = $form.Font
        }
        Set-ButtonBorder $Control $Control.Focused
    } elseif ($type -in 'TextBox', 'ListBox', 'NumericUpDown') {
        $Control.BackColor = $Palette.Input
        $Control.ForeColor = $Palette.Text
        if ($type -ne 'NumericUpDown') { $Control.BorderStyle = [System.Windows.Forms.BorderStyle]::Fixed3D }
    } elseif ($type -eq 'Label') {
        if ($role -eq 'title') {
            $Control.ForeColor = $Palette.Accent
            $Control.Font = New-Object System.Drawing.Font('Segoe UI', ($form.Font.Size + 6), [System.Drawing.FontStyle]::Bold)
        } elseif ($role -eq 'muted') {
            $Control.ForeColor = $Palette.Muted
        } elseif ($role -like 'status:*') {
            $Control.ForeColor = Get-StatusColor $role.Substring(7)
        } else {
            $Control.ForeColor = $Palette.Text
        }
    } elseif ($type -in 'CheckBox', 'RadioButton') {
        $Control.ForeColor = $Palette.Text
    } elseif ($type -eq 'GroupBox') {
        $Control.BackColor = $Palette.Surface
        $Control.ForeColor = $Palette.Text
    } elseif ($type -eq 'PictureBox') {
        $Control.BackColor = $Palette.Input
    } elseif ($role -eq 'surface') {
        $Control.BackColor = $Palette.Surface
        $Control.ForeColor = $Palette.Text
    }
    foreach ($child in $Control.Controls) { Set-ControlTheme $child $Palette }
}

function Set-TitleBarMode([bool]$Dark) {
    $form = $script:Ui.Form
    if ((-not $form.IsHandleCreated) -or $script:NativeUnavailable) { return }
    try {
        $value = if ($Dark) { 1 } else { 0 }
        [void][Native.Dwm]::DwmSetWindowAttribute($form.Handle, 20, [ref]$value, 4)
    } catch {
        $script:NativeUnavailable = $true
    }
}

function Get-SelectedChoice($Group) {
    foreach ($choice in $Group.Keys) { if ($Group[$choice].Checked) { return $choice } }
    return $null
}

function Update-Theme {
    $palette = Get-Palette (Get-SelectedChoice $script:Ui.Radios['Theme'])
    $script:Palette = $palette
    $form = $script:Ui.Form
    $form.SuspendLayout()
    $form.Font = New-Object System.Drawing.Font('Segoe UI', [single]$script:Ui.FontSize.Value)
    $form.BackColor = $palette.Window
    $form.ForeColor = $palette.Text
    Set-ControlTheme $form $palette
    $form.ResumeLayout($true)
    Set-TitleBarMode ($palette.Name -eq 'Dark')
}

function Show-Message([string]$Text, [string]$Buttons = 'OK', [string]$Icon = 'Information') {
    return [System.Windows.Forms.MessageBox]::Show($script:Ui.Form, $Text, $script:AppName, $Buttons, $Icon)
}

function New-Label([string]$Text, [string]$Role = 'normal', [int]$MaxWidth = 0) {
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Text
    $label.Tag = $Role
    $label.AutoSize = $true
    $label.Anchor = 'Left'
    $label.Margin = New-Object System.Windows.Forms.Padding(0, 6, 8, 6)
    if ($MaxWidth -gt 0) { $label.MaximumSize = New-Object System.Drawing.Size($MaxWidth, 0) }
    return $label
}

function New-Button([string]$Text, [string]$Name, [string]$Role = 'normal') {
    $button = New-Object System.Windows.Forms.Button
    $button.Text = $Text
    $button.Name = $Name
    $button.Tag = $Role
    $button.AutoSize = $true
    $button.AutoSizeMode = 'GrowAndShrink'
    $button.MinimumSize = New-Object System.Drawing.Size(96, 34)
    $button.Padding = New-Object System.Windows.Forms.Padding(8, 2, 8, 2)
    $button.Margin = New-Object System.Windows.Forms.Padding(0, 4, 8, 4)
    $button.UseVisualStyleBackColor = $false
    $button.Add_Enter({ Set-ButtonBorder $this $true })
    $button.Add_Leave({ Set-ButtonBorder $this $false })
    return $button
}

function New-TextBox([string]$Name, [string]$AccessibleName) {
    $box = New-Object System.Windows.Forms.TextBox
    $box.Name = $Name
    $box.AccessibleName = $AccessibleName
    $box.Anchor = 'Left,Right'
    $box.Margin = New-Object System.Windows.Forms.Padding(0, 4, 8, 4)
    return $box
}

function New-CheckBox([string]$Text, [string]$Name) {
    $box = New-Object System.Windows.Forms.CheckBox
    $box.Text = $Text
    $box.Name = $Name
    $box.AutoSize = $true
    $box.Margin = New-Object System.Windows.Forms.Padding(0, 6, 0, 6)
    return $box
}

function New-Table([int]$Columns) {
    $table = New-Object System.Windows.Forms.TableLayoutPanel
    $table.ColumnCount = $Columns
    $table.AutoSize = $true
    $table.AutoSizeMode = 'GrowAndShrink'
    return $table
}

function Add-PageRow($Table, $Control, [int]$Span, [string]$SizeType, [single]$Size) {
    $row = $Table.RowCount
    $Table.RowCount = $row + 1
    [void]$Table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle($SizeType, $Size)))
    $Table.Controls.Add($Control, 0, $row)
    if ($Span -gt 1) { $Table.SetColumnSpan($Control, $Span) }
}

function Add-TableRow($Table, $Controls, $Spans) {
    $row = $Table.RowCount
    $Table.RowCount = $row + 1
    [void]$Table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
    $column = 0
    for ($i = 0; $i -lt $Controls.Count; $i++) {
        $span = [int]$Spans[$i]
        if ($null -ne $Controls[$i]) {
            $Table.Controls.Add($Controls[$i], $column, $row)
            if ($span -gt 1) { $Table.SetColumnSpan($Controls[$i], $span) }
        }
        $column += $span
    }
}

function Set-PathColumns($Table) {
    [void]$Table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
    [void]$Table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
    [void]$Table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
    [void]$Table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
}

function Set-PairColumns($Table) {
    [void]$Table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
    [void]$Table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 50)))
    [void]$Table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
    [void]$Table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 50)))
}

function New-Section([string]$Title, [switch]$Pairs) {
    $group = New-Object System.Windows.Forms.GroupBox
    $group.Text = $Title
    $group.Dock = 'Top'
    $group.AutoSize = $true
    $group.AutoSizeMode = 'GrowAndShrink'
    $group.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 12)
    $group.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 14)
    $table = New-Table 4
    if ($Pairs) { Set-PairColumns $table } else { Set-PathColumns $table }
    $table.Dock = 'Top'
    $group.Controls.Add($table)
    return [pscustomobject]@{ Group = $group; Table = $table }
}

function Write-Log([string]$Text) {
    $script:Ui.Log.AppendText(('[{0:HH:mm:ss}] {1}{2}' -f (Get-Date), $Text, [Environment]::NewLine))
}

function Set-Busy([bool]$Busy) {
    $script:Ui.Busy = $Busy
    foreach ($control in $script:Ui.BusyControls) { $control.Enabled = -not $Busy }
    $script:Ui.CancelButton.Enabled = $Busy
    $script:Ui.Form.Cursor = if ($Busy) { [System.Windows.Forms.Cursors]::AppStarting } else { [System.Windows.Forms.Cursors]::Default }
}

function Add-VideoItem([string]$Path) {
    foreach ($existing in $script:VideoPaths) { if ($existing -ieq $Path) { return $false } }
    $file = Get-Item -LiteralPath $Path
    $script:VideoPaths.Add($Path)
    [void]$script:Ui.List.Items.Add(('{0}  ({1:N1} MB)' -f $file.Name, ($file.Length / 1MB)))
    return $true
}

function Add-VideoFiles($Paths) {
    $added = 0
    foreach ($path in $Paths) {
        if ((Test-File $path) -and ([IO.Path]::GetExtension($path) -ieq '.mp4')) {
            if (Add-VideoItem $path) { $added++ }
        } else {
            Write-Log "Omitido (no es un MP4): $path"
        }
    }
    if ($added) { Write-Log "Videos agregados: $added" }
    Update-SelectionInfo
}

function Import-VideoFolder {
    $folder = $script:Cfg['VideoDir']
    if (-not (Test-Folder $folder)) {
        Write-Log "No existe la carpeta de videos configurada: $folder. Ajusta la ruta en Configuración."
        return
    }
    $script:Ui.List.BeginUpdate()
    $script:Ui.List.Items.Clear()
    $script:VideoPaths.Clear()
    foreach ($file in (Get-Files $folder '*.mp4')) { [void](Add-VideoItem $file.FullName) }
    $script:Ui.List.EndUpdate()
    Write-Log ("Videos cargados desde {0}: {1}" -f $folder, $script:VideoPaths.Count)
    Update-SelectionInfo
}

function Remove-SelectedVideos {
    $indices = @($script:Ui.List.SelectedIndices | Sort-Object -Descending)
    foreach ($index in $indices) {
        $script:Ui.List.Items.RemoveAt($index)
        $script:VideoPaths.RemoveAt($index)
    }
    Update-SelectionInfo
}

function Clear-VideoList {
    $script:Ui.List.Items.Clear()
    $script:VideoPaths.Clear()
    Update-SelectionInfo
}

function Select-AllVideos {
    for ($i = 0; $i -lt $script:Ui.List.Items.Count; $i++) { $script:Ui.List.SetSelected($i, $true) }
}

function Update-SelectionInfo {
    $script:Ui.SelectionInfo.Text = '{0} de {1} seleccionados' -f $script:Ui.List.SelectedIndices.Count, $script:Ui.List.Items.Count
}

function Select-VideosWithDialog {
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Agregar videos MP4'
    $dialog.Filter = 'MP4 (*.mp4)|*.mp4|Todos (*.*)|*.*'
    $dialog.Multiselect = $true
    if (Test-Folder $script:Cfg['VideoDir']) { $dialog.InitialDirectory = $script:Cfg['VideoDir'] }
    if ($dialog.ShowDialog($script:Ui.Form) -eq 'OK') { Add-VideoFiles $dialog.FileNames }
    $dialog.Dispose()
}

function Select-CoverWithDialog {
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Elegir portada PNG'
    $dialog.Filter = 'PNG (*.png)|*.png|Todos (*.*)|*.*'
    $dialog.Multiselect = $false
    if (Test-Folder $script:Cfg['CoverDir']) { $dialog.InitialDirectory = $script:Cfg['CoverDir'] }
    if ($dialog.ShowDialog($script:Ui.Form) -eq 'OK') { $script:Ui.CoverPath.Text = $dialog.FileName }
    $dialog.Dispose()
}

function Select-OutputWithDialog {
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Selecciona la carpeta de salida'
    $dialog.ShowNewFolderButton = $true
    $current = $script:Ui.OutPath.Text.Trim().Trim('"')
    if (Test-Folder $current) { $dialog.SelectedPath = $current }
    if ($dialog.ShowDialog($script:Ui.Form) -eq 'OK') { $script:Ui.OutPath.Text = $dialog.SelectedPath }
    $dialog.Dispose()
}

function Update-CoverPreview {
    $picture = $script:Ui.Preview
    $old = $picture.Image
    $picture.Image = $null
    if ($old) { $old.Dispose() }
    $path = $script:Ui.CoverPath.Text.Trim().Trim('"')
    if (-not (Test-File $path)) { return }
    try {
        $stream = [System.IO.MemoryStream]::new([IO.File]::ReadAllBytes($path))
        $picture.Image = [System.Drawing.Image]::FromStream($stream)
    } catch {
        Write-Log 'No se pudo mostrar la vista previa de la portada.'
    }
}

function Get-SelectedVideoPaths {
    $paths = @()
    foreach ($index in $script:Ui.List.SelectedIndices) { $paths += $script:VideoPaths[$index] }
    return $paths
}

function Start-CoverProcessing {
    $selected = @(Get-SelectedVideoPaths)
    if (-not $selected.Count) {
        [void](Show-Message 'Selecciona al menos un video de la lista.' 'OK' 'Warning')
        $script:Ui.List.Focus()
        return
    }
    $cover = $script:Ui.CoverPath.Text.Trim().Trim('"')
    if (-not (Test-File $cover)) {
        [void](Show-Message 'Elige una portada PNG válida.' 'OK' 'Warning')
        $script:Ui.CoverPath.Focus()
        return
    }
    $outputDir = $script:Ui.OutPath.Text.Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($outputDir)) {
        [void](Show-Message 'Indica la carpeta de salida.' 'OK' 'Warning')
        $script:Ui.OutPath.Focus()
        return
    }
    $executable = Find-Tool $script:Cfg['FFmpeg']
    if (-not $executable) {
        [void](Show-Message 'No se encontró FFmpeg. Revisa su ruta en Configuración.' 'OK' 'Error')
        Show-Page 'Settings'
        return
    }
    if ($script:Cfg['ConfirmBeforeProcess']) {
        $question = "Se insertará la portada en {0} video(s). Los originales no se modifican.`n`n¿Continuar?" -f $selected.Count
        if ((Show-Message $question 'YesNo' 'Question') -ne 'Yes') { return }
    }
    $script:CancelRequested = $false
    $ok = 0
    $failed = 0
    $progress = $script:Ui.Progress
    $progress.Maximum = $selected.Count
    $progress.Value = 0
    Set-Busy $true
    try {
        for ($i = 0; $i -lt $selected.Count; $i++) {
            if ($script:CancelRequested) { break }
            $video = $selected[$i]
            Set-StatusText $script:Ui.Status 'muted' ('Procesando {0} de {1}: {2}' -f ($i + 1), $selected.Count, [IO.Path]::GetFileName($video))
            Write-Log "Procesando: $video"
            $destination = $null
            try {
                $destination = Get-OutputPath $video $outputDir
                $arguments = Get-CoverArguments $video $cover $destination ([bool]$script:Cfg['Overwrite'])
                $result = Invoke-FFmpegHidden $executable $arguments
                if ($result.Cancelled) {
                    Remove-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue
                    Write-Log 'Proceso cancelado.'
                    break
                }
                if ($result.ExitCode -ne 0) { throw "FFmpeg terminó con código $($result.ExitCode). $($result.Output)" }
                if ($result.Output) { Write-Log "Aviso de FFmpeg: $($result.Output)" }
                $ok++
                Write-Log "Listo: $destination"
            } catch {
                $failed++
                if ($destination) { Remove-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue }
                Write-Log "ERROR: $($_.Exception.Message)"
            }
            $progress.Value = $i + 1
        }
    } finally {
        Set-Busy $false
    }
    $summary = 'Terminado: {0} correcto(s), {1} con error.' -f $ok, $failed
    if ($script:CancelRequested) { $summary = 'Cancelado. ' + $summary }
    $kind = if ($failed) { 'error' } else { 'ok' }
    Set-StatusText $script:Ui.Status $kind $summary
    Write-Log $summary
    if ($ok -gt 0 -and $script:Cfg['AutoOpen']) { Open-OutputFolder $outputDir }
}

function New-ProcessPage {
    $ui = $script:Ui
    $page = New-Object System.Windows.Forms.TableLayoutPanel
    $page.Dock = 'Fill'
    $page.ColumnCount = 2
    $page.Padding = New-Object System.Windows.Forms.Padding(16)
    [void]$page.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
    [void]$page.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))

    Add-PageRow $page (New-Label 'Insertar portadas en videos' 'title') 2 'AutoSize' 0
    Add-PageRow $page (New-Label 'Selecciona uno o varios MP4, elige una portada PNG y pulsa Insertar. Los originales nunca se modifican. También puedes arrastrar archivos MP4 a la lista.' 'muted' 760) 2 'AutoSize' 0

    $toolbar = New-Object System.Windows.Forms.FlowLayoutPanel
    $toolbar.AutoSize = $true
    $toolbar.Dock = 'Fill'
    $toolbar.WrapContents = $true
    $loadButton = New-Button 'Ca&rgar carpeta' 'load_folder'
    $loadButton.Add_Click({ Import-VideoFolder })
    $addButton = New-Button '&Agregar videos...' 'add_videos'
    $addButton.Add_Click({ Select-VideosWithDialog })
    $allButton = New-Button 'Seleccionar &todo' 'select_all'
    $allButton.Add_Click({ Select-AllVideos })
    $removeButton = New-Button '&Quitar seleccionados' 'remove_selected'
    $removeButton.Add_Click({ Remove-SelectedVideos })
    $clearButton = New-Button '&Limpiar lista' 'clear_list'
    $clearButton.Add_Click({ Clear-VideoList })
    $info = New-Label '' 'muted'
    $info.Margin = New-Object System.Windows.Forms.Padding(8, 12, 0, 6)
    foreach ($control in @($loadButton, $addButton, $allButton, $removeButton, $clearButton, $info)) { $toolbar.Controls.Add($control) }
    $ui.SelectionInfo = $info
    Add-PageRow $page $toolbar 2 'AutoSize' 0

    $list = New-Object System.Windows.Forms.ListBox
    $list.Dock = 'Fill'
    $list.SelectionMode = 'MultiExtended'
    $list.HorizontalScrollbar = $true
    $list.AllowDrop = $true
    $list.AccessibleName = 'Lista de videos MP4'
    $list.Margin = New-Object System.Windows.Forms.Padding(0, 4, 12, 4)
    $list.Add_SelectedIndexChanged({ Update-SelectionInfo })
    $list.Add_DragEnter({
            param($sender, $e)
            if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy }
        })
    $list.Add_DragDrop({
            param($sender, $e)
            Add-VideoFiles ($e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop))
        })
    $list.Add_KeyDown({
            param($sender, $e)
            if ($e.KeyCode -eq 'Delete') { Remove-SelectedVideos }
        })
    $ui.List = $list

    $previewGroup = New-Object System.Windows.Forms.GroupBox
    $previewGroup.Text = 'Vista previa de portada'
    $previewGroup.Dock = 'Fill'
    $previewGroup.MinimumSize = New-Object System.Drawing.Size(230, 200)
    $previewGroup.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 4)
    $picture = New-Object System.Windows.Forms.PictureBox
    $picture.Dock = 'Fill'
    $picture.SizeMode = 'Zoom'
    $picture.AccessibleName = 'Vista previa de la portada seleccionada'
    $previewGroup.Controls.Add($picture)
    $ui.Preview = $picture
    $listRow = $page.RowCount
    $page.RowCount = $listRow + 1
    [void]$page.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 55)))
    $page.Controls.Add($list, 0, $listRow)
    $page.Controls.Add($previewGroup, 1, $listRow)

    $fields = New-Table 4
    Set-PathColumns $fields
    $fields.Dock = 'Fill'
    $coverLabel = New-Label '&Portada PNG'
    $coverBox = New-TextBox 'cover_path' 'Ruta de la portada PNG'
    $coverBox.Add_TextChanged({ Update-CoverPreview })
    $coverBrowse = New-Button 'Examinar...' 'cover_browse'
    $coverBrowse.Add_Click({ Select-CoverWithDialog })
    Add-TableRow $fields @($coverLabel, $coverBox, $coverBrowse) @(1, 1, 2)
    $outLabel = New-Label 'Carpeta de &salida'
    $outBox = New-TextBox 'out_path' 'Carpeta de salida'
    $outBox.Text = $script:Cfg['OutputDir']
    $outBrowse = New-Button 'Examinar...' 'out_browse'
    $outBrowse.Add_Click({ Select-OutputWithDialog })
    $outOpen = New-Button 'A&brir' 'out_open'
    $outOpen.Add_Click({ Open-OutputFolder ($script:Ui.OutPath.Text.Trim().Trim('"')) })
    Add-TableRow $fields @($outLabel, $outBox, $outBrowse, $outOpen) @(1, 1, 1, 1)
    $ui.CoverPath = $coverBox
    $ui.OutPath = $outBox
    $ui.FieldsTable = $fields
    Add-PageRow $page $fields 2 'AutoSize' 0

    $actions = New-Object System.Windows.Forms.FlowLayoutPanel
    $actions.AutoSize = $true
    $actions.Dock = 'Fill'
    $processButton = New-Button '&Insertar portada en seleccionados' 'process' 'primary'
    $processButton.Add_Click({ Start-CoverProcessing })
    $cancelButton = New-Button '&Cancelar' 'cancel'
    $cancelButton.Enabled = $false
    $cancelButton.Add_Click({ $script:CancelRequested = $true })
    $actions.Controls.Add($processButton)
    $actions.Controls.Add($cancelButton)
    $ui.ProcessButton = $processButton
    $ui.CancelButton = $cancelButton
    Add-PageRow $page $actions 2 'AutoSize' 0

    $progress = New-Object System.Windows.Forms.ProgressBar
    $progress.Dock = 'Fill'
    $progress.Height = 18
    $progress.Style = 'Continuous'
    $progress.AccessibleName = 'Progreso del procesamiento'
    $progress.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 4)
    $ui.Progress = $progress
    Add-PageRow $page $progress 2 'AutoSize' 0

    $status = New-Label 'Listo.' 'status:muted'
    $status.AccessibleName = 'Estado del procesamiento'
    $ui.Status = $status
    Add-PageRow $page $status 2 'AutoSize' 0

    $log = New-Object System.Windows.Forms.TextBox
    $log.Multiline = $true
    $log.ReadOnly = $true
    $log.ScrollBars = 'Vertical'
    $log.Dock = 'Fill'
    $log.AccessibleName = 'Registro de actividad'
    $ui.Log = $log
    Add-PageRow $page $log 2 'Percent' 45

    $ui.BusyControls = @($ui.NavPanel, $toolbar, $list, $fields, $processButton, $ui.Pages['Settings'], $ui.Pages['Metadata'])
    return $page
}

function ConvertTo-InvariantDouble($Value) {
    $number = 0.0
    $styles = [System.Globalization.NumberStyles]::Float
    if ([double]::TryParse([string]$Value, $styles, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) { return $number }
    return $null
}

function Get-MediaSummary($Data) {
    $lines = @("Contenedor: $($Data.format.format_name)")
    $duration = ConvertTo-InvariantDouble $Data.format.duration
    if ($null -ne $duration) { $lines += ('Duración: {0}' -f [TimeSpan]::FromSeconds($duration).ToString('hh\:mm\:ss')) }
    $size = ConvertTo-InvariantDouble $Data.format.size
    if ($null -ne $size) { $lines += ('Tamaño: {0:N1} MB' -f ($size / 1MB)) }
    $bitrate = ConvertTo-InvariantDouble $Data.format.bit_rate
    if ($null -ne $bitrate) { $lines += ('Bitrate total: {0:N0} kbps' -f ($bitrate / 1000)) }
    foreach ($stream in $Data.streams) {
        $cover = if ($stream.disposition -and $stream.disposition.attached_pic -eq 1) { ' (portada adjunta)' } else { '' }
        if ($stream.codec_type -eq 'video') {
            $fps = ''
            $parts = ([string]$stream.r_frame_rate).Split('/')
            if ($parts.Count -eq 2 -and (ConvertTo-InvariantDouble $parts[1])) {
                $fps = ' {0:N2} fps' -f ((ConvertTo-InvariantDouble $parts[0]) / (ConvertTo-InvariantDouble $parts[1]))
            }
            $lines += "Stream $($stream.index): video $($stream.codec_name) $($stream.width)x$($stream.height)$fps$cover"
        } elseif ($stream.codec_type -eq 'audio') {
            $lines += "Stream $($stream.index): audio $($stream.codec_name) $($stream.channels) canal(es) $($stream.sample_rate) Hz"
        } else {
            $lines += "Stream $($stream.index): $($stream.codec_type) $($stream.codec_name)"
        }
    }
    return ($lines -join [Environment]::NewLine)
}

function Get-MetadataPath {
    return $script:Ui.MetaPath.Text.Trim().Trim('"')
}

function Import-MetadataFromVideo {
    $path = Get-MetadataPath
    if (-not (Test-File $path)) {
        Set-StatusText $script:Ui.MetaStatus 'error' 'Error: elige un video MP4 válido.'
        return
    }
    try {
        $data = Get-MediaInfo $path
    } catch {
        Set-StatusText $script:Ui.MetaStatus 'error' "Error: no se pudo leer el video. $($_.Exception.Message)"
        return
    }
    $current = @{}
    if ($data.format.tags) { foreach ($property in $data.format.tags.PSObject.Properties) { $current[$property.Name] = [string]$property.Value } }
    $script:Ui.MetaOriginal = @{}
    $script:Ui.MetaLoadedPath = $path
    $filled = 0
    foreach ($key in $script:MetadataFields.Keys) {
        $value = ''
        if ($current.ContainsKey($key)) { $value = $current[$key] }
        if ($value) { $filled++ }
        $script:Ui.MetaFields[$key].Text = $value
        $script:Ui.MetaOriginal[$key] = $value
    }
    $script:Ui.MetaInfo.Text = Get-MediaSummary $data
    Set-StatusText $script:Ui.MetaStatus 'ok' "Metadatos cargados: $filled campo(s) con valor."
}

function Select-MetadataVideo {
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Elegir video MP4'
    $dialog.Filter = 'MP4 (*.mp4)|*.mp4|Todos (*.*)|*.*'
    $dialog.Multiselect = $false
    if (Test-Folder $script:Cfg['VideoDir']) { $dialog.InitialDirectory = $script:Cfg['VideoDir'] }
    if ($dialog.ShowDialog($script:Ui.Form) -eq 'OK') {
        $script:Ui.MetaPath.Text = $dialog.FileName
        Import-MetadataFromVideo
    }
    $dialog.Dispose()
}

function Use-ListVideoForMetadata {
    $selected = @(Get-SelectedVideoPaths)
    if (-not $selected.Count) {
        Set-StatusText $script:Ui.MetaStatus 'warn' 'Aviso: selecciona un video en la lista de la pantalla Procesar.'
        return
    }
    $script:Ui.MetaPath.Text = $selected[0]
    Import-MetadataFromVideo
}

function Restore-LoadedMetadata {
    if (-not $script:Ui.MetaLoadedPath) {
        Set-StatusText $script:Ui.MetaStatus 'warn' 'Aviso: aún no hay metadatos cargados.'
        return
    }
    foreach ($key in $script:MetadataFields.Keys) { $script:Ui.MetaFields[$key].Text = $script:Ui.MetaOriginal[$key] }
    Set-StatusText $script:Ui.MetaStatus 'ok' 'Campos restaurados a los valores cargados.'
}

function Save-MetadataCopy {
    $ui = $script:Ui
    $path = $ui.MetaLoadedPath
    if (-not $path) {
        Set-StatusText $ui.MetaStatus 'error' 'Error: primero carga los metadatos de un video.'
        return
    }
    if ((Get-MetadataPath) -ine $path) {
        Set-StatusText $ui.MetaStatus 'warn' 'Aviso: cambiaste la ruta del video; pulsa Cargar metadatos para el video elegido.'
        return
    }
    $executable = Find-Tool $script:Cfg['FFmpeg']
    if (-not $executable) {
        Set-StatusText $ui.MetaStatus 'error' 'Error: no se encontró FFmpeg. Revisa su ruta en Configuración.'
        return
    }
    $changes = @()
    foreach ($key in $script:MetadataFields.Keys) {
        $value = $ui.MetaFields[$key].Text.Trim()
        if ($value -ne $ui.MetaOriginal[$key]) { $changes += "$key=$value" }
    }
    if (-not $changes.Count) {
        Set-StatusText $ui.MetaStatus 'warn' 'Aviso: no hay cambios que guardar.'
        return
    }
    $outputDir = $ui.OutPath.Text.Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($outputDir)) { $outputDir = $script:Cfg['OutputDir'] }
    $script:CancelRequested = $false
    Set-Busy $true
    $destination = $null
    try {
        $destination = Get-OutputPath $path $outputDir '_META'
        $overwrite = if ($script:Cfg['Overwrite']) { '-y' } else { '-n' }
        $arguments = @('-hide_banner', '-nostdin', '-loglevel', 'warning', '-nostats', $overwrite, '-i', $path, '-map', '0', '-c', 'copy')
        foreach ($change in $changes) { $arguments += @('-metadata', $change) }
        $arguments += $destination
        Set-StatusText $ui.MetaStatus 'muted' 'Guardando metadatos...'
        $result = Invoke-FFmpegHidden $executable $arguments
        if ($result.ExitCode -ne 0) { throw "FFmpeg terminó con código $($result.ExitCode). $($result.Output)" }
        Set-StatusText $ui.MetaStatus 'ok' "Guardado en una copia: $destination"
        Write-Log "Metadatos guardados en copia: $destination"
    } catch {
        if ($destination) { Remove-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue }
        Set-StatusText $ui.MetaStatus 'error' "Error: $($_.Exception.Message)"
    } finally {
        Set-Busy $false
    }
    if ($destination -and (Test-File $destination) -and $script:Cfg['AutoOpen']) { Open-OutputFolder $outputDir }
}

function Copy-MetadataPrompt {
    $path = Get-MetadataPath
    if (-not (Test-File $path)) {
        Set-StatusText $script:Ui.MetaStatus 'error' 'Error: elige un video MP4 válido para generar el prompt.'
        return
    }
    try {
        New-Prompt $path | Set-Clipboard
        Set-StatusText $script:Ui.MetaStatus 'ok' 'Prompt copiado. Pégalo en ChatGPT y luego pega aquí el JSON que te devuelva.'
    } catch {
        Set-StatusText $script:Ui.MetaStatus 'error' "Error: $($_.Exception.Message)"
    }
}

function Import-MetadataJson {
    $text = $script:Ui.MetaJson.Text
    if ([string]::IsNullOrWhiteSpace($text)) {
        Set-StatusText $script:Ui.MetaStatus 'warn' 'Aviso: pega primero el JSON en el recuadro.'
        return
    }
    $clean = (($text -split "`r?`n") | Where-Object { $_ -notmatch '^\s*```' }) -join "`n"
    try {
        $object = $clean | ConvertFrom-Json
    } catch {
        Set-StatusText $script:Ui.MetaStatus 'error' 'Error: el texto no es un JSON válido.'
        return
    }
    if ($object -isnot [pscustomobject]) {
        Set-StatusText $script:Ui.MetaStatus 'error' 'Error: el JSON debe ser un objeto con los campos de metadatos.'
        return
    }
    $filled = 0
    $unknown = @()
    foreach ($property in $object.PSObject.Properties) {
        $key = $property.Name.ToLowerInvariant()
        if (-not $script:MetadataFields.Contains($key)) { $unknown += $property.Name; continue }
        if ($null -ne $property.Value -and [string]$property.Value -ne '') {
            $script:Ui.MetaFields[$key].Text = [string]$property.Value
            $filled++
        }
    }
    $message = "Campos llenados desde el JSON: $filled. Revísalos y pulsa Guardar en una copia."
    if ($unknown.Count) { $message += " Ignorados: $($unknown -join ', ')." }
    Set-StatusText $script:Ui.MetaStatus 'ok' $message
}

function New-MetadataPage {
    $ui = $script:Ui
    $page = New-Object System.Windows.Forms.TableLayoutPanel
    $page.Dock = 'Fill'
    $page.ColumnCount = 1
    [void]$page.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))

    $scroll = New-Object System.Windows.Forms.Panel
    $scroll.Dock = 'Fill'
    $scroll.AutoScroll = $true
    $scroll.Padding = New-Object System.Windows.Forms.Padding(16)
    $stack = New-Table 1
    $stack.Dock = 'Top'
    [void]$stack.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
    $scroll.Controls.Add($stack)
    Add-PageRow $stack (New-Label 'Metadatos' 'title') 1 'AutoSize' 0
    Add-PageRow $stack (New-Label 'Elige un video, carga sus metadatos, edítalos y guarda. Se crea una copia en la carpeta de salida (sufijo _META); el original no se modifica.' 'muted' 760) 1 'AutoSize' 0

    $video = New-Section 'Video'
    $pathBox = New-TextBox 'meta_path' 'Ruta del video'
    $ui.MetaPath = $pathBox
    $browse = New-Button 'Examinar...' 'meta_browse'
    $browse.Add_Click({ Select-MetadataVideo })
    $fromList = New-Button 'Usar de la &lista' 'meta_from_list'
    $fromList.Add_Click({ Use-ListVideoForMetadata })
    Add-TableRow $video.Table @((New-Label '&Video'), $pathBox, $browse, $fromList) @(1, 1, 1, 1)
    $load = New-Button 'Cargar &metadatos' 'meta_load'
    $load.Add_Click({ Import-MetadataFromVideo })
    Add-TableRow $video.Table @($null, $load) @(1, 3)
    Add-PageRow $stack $video.Group 1 'AutoSize' 0

    $fields = New-Section 'Campos de metadatos' -Pairs
    $wide = @('title', 'description', 'comment', 'synopsis', 'keywords')
    $multiline = @('description', 'comment', 'synopsis')
    foreach ($key in $wide) {
        $box = New-TextBox "meta_$key" $script:MetadataFields[$key]
        if ($multiline -contains $key) {
            $box.Multiline = $true
            $box.AcceptsReturn = $true
            $box.ScrollBars = 'Vertical'
            $box.MinimumSize = New-Object System.Drawing.Size(0, 64)
        }
        $ui.MetaFields[$key] = $box
        Add-TableRow $fields.Table @((New-Label $script:MetadataFields[$key]), $box) @(1, 3)
    }
    $short = @($script:MetadataFields.Keys | Where-Object { $wide -notcontains $_ })
    for ($i = 0; $i -lt $short.Count; $i += 2) {
        $controls = @()
        for ($j = $i; $j -lt [Math]::Min($i + 2, $short.Count); $j++) {
            $key = $short[$j]
            $box = New-TextBox "meta_$key" $script:MetadataFields[$key]
            $ui.MetaFields[$key] = $box
            $controls += (New-Label $script:MetadataFields[$key])
            $controls += $box
        }
        Add-TableRow $fields.Table $controls @(1, 1, 1, 1)
    }
    Add-PageRow $stack $fields.Group 1 'AutoSize' 0

    $assistant = New-Section 'Asistente con ChatGPT'
    $assistantFlow = New-Object System.Windows.Forms.FlowLayoutPanel
    $assistantFlow.AutoSize = $true
    $assistantFlow.WrapContents = $true
    $copyPrompt = New-Button 'Copiar &prompt para ChatGPT' 'meta_prompt'
    $copyPrompt.Add_Click({ Copy-MetadataPrompt })
    $paste = New-Button 'Pe&gar del portapapeles' 'meta_paste'
    $paste.Add_Click({ $script:Ui.MetaJson.Text = [string](Get-Clipboard -Raw) })
    $fill = New-Button 'Llenar c&ampos desde JSON' 'meta_fill'
    $fill.Add_Click({ Import-MetadataJson })
    foreach ($control in @($copyPrompt, $paste, $fill)) { $assistantFlow.Controls.Add($control) }
    Add-TableRow $assistant.Table @($assistantFlow) @(4)
    $json = New-TextBox 'meta_json' 'JSON de metadatos devuelto por ChatGPT'
    $json.Multiline = $true
    $json.ScrollBars = 'Vertical'
    $json.AcceptsReturn = $true
    $json.MinimumSize = New-Object System.Drawing.Size(0, 100)
    $ui.MetaJson = $json
    Add-TableRow $assistant.Table @($json) @(4)
    Add-PageRow $stack $assistant.Group 1 'AutoSize' 0

    $technical = New-Section 'Datos técnicos'
    $info = New-TextBox 'meta_info' 'Datos técnicos del video'
    $info.Multiline = $true
    $info.ReadOnly = $true
    $info.ScrollBars = 'Vertical'
    $info.MinimumSize = New-Object System.Drawing.Size(0, 130)
    $ui.MetaInfo = $info
    Add-TableRow $technical.Table @($info) @(4)
    Add-PageRow $stack $technical.Group 1 'AutoSize' 0

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.AutoSize = $true
    $bar.Dock = 'Fill'
    $bar.Padding = New-Object System.Windows.Forms.Padding(16, 4, 16, 4)
    $bar.Tag = 'surface'
    $save = New-Button 'Guardar en una &copia' 'meta_save' 'primary'
    $save.Add_Click({ Save-MetadataCopy })
    $restore = New-Button '&Restaurar valores cargados' 'meta_restore'
    $restore.Add_Click({ Restore-LoadedMetadata })
    $status = New-Label 'Elige un video y pulsa Cargar metadatos.' 'status:muted'
    $status.Margin = New-Object System.Windows.Forms.Padding(8, 12, 0, 6)
    $status.AccessibleName = 'Estado de los metadatos'
    $ui.MetaStatus = $status
    foreach ($control in @($save, $restore, $status)) { $bar.Controls.Add($control) }

    Add-PageRow $page $scroll 1 'Percent' 100
    Add-PageRow $page $bar 1 'AutoSize' 0
    return $page
}

function Update-FieldStatus([string]$Key) {
    $text = $script:Ui.Fields[$Key].Text.Trim().Trim('"')
    $label = $script:Ui.FieldStatus[$Key]
    if ($script:Ui.FieldKinds[$Key] -eq 'tool') {
        $found = Find-Tool $text
        if ($found) { Set-StatusText $label 'ok' "Correcto: se encontró $found" }
        else { Set-StatusText $label 'error' 'Error: no se encontró el ejecutable. Usa Examinar o Detectar automáticamente.' }
    } elseif (Test-Folder $text) {
        Set-StatusText $label 'ok' 'Correcto: la carpeta existe.'
    } elseif ($Key -eq 'OutputDir') {
        Set-StatusText $label 'warn' 'Aviso: la carpeta no existe; se creará al procesar.'
    } else {
        Set-StatusText $label 'error' 'Error: la carpeta no existe.'
    }
}

function Get-SettingsFromControls {
    $values = New-Settings $script:Cfg
    foreach ($key in $script:Ui.Fields.Keys) { $values[$key] = $script:Ui.Fields[$key].Text.Trim().Trim('"') }
    foreach ($key in $script:Ui.Checks.Keys) { $values[$key] = $script:Ui.Checks[$key].Checked }
    foreach ($key in $script:Ui.Radios.Keys) { $values[$key] = Get-SelectedChoice $script:Ui.Radios[$key] }
    $values['FontSize'] = [int]$script:Ui.FontSize.Value
    return (New-Settings $values)
}

function Test-SettingsDirty {
    if ($script:Ui.Remember.Checked -ne [bool]$script:Store.Remember) { return $true }
    return (-not (Test-SettingsEqual (Get-SettingsFromControls) $script:Cfg))
}

function Update-DefaultsInfo {
    if ($script:Store.UserDefaults) { Set-StatusText $script:Ui.DefaultsInfo 'ok' 'Predeterminados propios: definidos.' }
    else { Set-StatusText $script:Ui.DefaultsInfo 'muted' 'Predeterminados propios: aún no definidos (se usan los de fábrica).' }
}

function Update-SettingsState {
    if ($script:Ui.Loading) { return }
    foreach ($key in $script:Ui.FieldStatus.Keys) { Update-FieldStatus $key }
    $dirty = Test-SettingsDirty
    $script:Ui.ApplyButton.Enabled = $dirty
    $script:Ui.DiscardButton.Enabled = $dirty
    if ($dirty) { Set-StatusText $script:Ui.StateLabel 'warn' 'Hay cambios sin aplicar.' }
    else { Set-StatusText $script:Ui.StateLabel 'muted' 'Sin cambios pendientes.' }
}

function Import-SettingsToControls($Values) {
    $ui = $script:Ui
    $ui.Loading = $true
    foreach ($key in $ui.Fields.Keys) { $ui.Fields[$key].Text = [string]$Values[$key] }
    foreach ($key in $ui.Checks.Keys) { $ui.Checks[$key].Checked = [bool]$Values[$key] }
    foreach ($key in $ui.Radios.Keys) {
        foreach ($choice in $ui.Radios[$key].Keys) { $ui.Radios[$key][$choice].Checked = ($choice -eq $Values[$key]) }
    }
    $ui.FontSize.Value = [decimal]$Values['FontSize']
    $ui.Loading = $false
    Update-Theme
    Update-SettingsState
}

function Invoke-ApplySettings {
    $values = Get-SettingsFromControls
    $problems = @(Get-SettingsProblems $values)
    if ($problems.Count) {
        [void](Show-Message ($problems -join "`n") 'OK' 'Warning')
        return $false
    }
    $script:Cfg = $values
    $script:Store.Remember = $script:Ui.Remember.Checked
    $saved = Save-Settings
    $script:Ui.OutPath.Text = $script:Cfg['OutputDir']
    Import-SettingsToControls $script:Cfg
    $script:Ui.Loading = $true
    $script:Ui.Remember.Checked = [bool]$script:Store.Remember
    $script:Ui.Loading = $false
    Update-DefaultsInfo
    Update-SettingsState
    if (-not $saved) { Set-StatusText $script:Ui.StateLabel 'error' "Aplicada, pero no se pudo guardar: $script:LastSaveError" }
    elseif ($script:Store.Remember) { Set-StatusText $script:Ui.StateLabel 'ok' 'Configuración aplicada y guardada para la próxima vez.' }
    else { Set-StatusText $script:Ui.StateLabel 'warn' 'Configuración aplicada solo para esta sesión (no se recordará).' }
    return $true
}

function Undo-SettingsChanges {
    $script:Ui.Loading = $true
    $script:Ui.Remember.Checked = [bool]$script:Store.Remember
    $script:Ui.Loading = $false
    Import-SettingsToControls $script:Cfg
}

function Save-AsUserDefaults {
    if (-not (Invoke-ApplySettings)) { return }
    $script:Store.UserDefaults = New-Settings $script:Cfg
    if (Save-Config) {
        Update-DefaultsInfo
        [void](Show-Message 'Listo. Estos valores serán tus predeterminados al cargarlos con el botón correspondiente y al iniciar cuando "Recordar configuración" esté desactivado.')
    } else {
        [void](Show-Message "No se pudo guardar: $script:LastSaveError" 'OK' 'Error')
    }
}

function Import-UserDefaults {
    if (-not $script:Store.UserDefaults) {
        [void](Show-Message 'Aún no has guardado predeterminados propios. Ajusta la configuración y usa "Guardar valores actuales como mis predeterminados".' 'OK' 'Information')
        return
    }
    Import-SettingsToControls $script:Store.UserDefaults
    Set-StatusText $script:Ui.StateLabel 'warn' 'Predeterminados propios cargados; pulsa Aplicar para usarlos.'
}

function Import-FactoryDefaults {
    Import-SettingsToControls (New-Settings $null)
    Set-StatusText $script:Ui.StateLabel 'warn' 'Valores de fábrica cargados; pulsa Aplicar para usarlos.'
}

function Select-FieldPath([string]$Key) {
    $field = $script:Ui.Fields[$Key]
    $current = $field.Text.Trim().Trim('"')
    if ($script:Ui.FieldKinds[$Key] -eq 'tool') {
        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Selecciona el ejecutable'
        $dialog.Filter = 'Ejecutables (*.exe)|*.exe|Todos los archivos (*.*)|*.*'
        if (Test-File $current) { $dialog.InitialDirectory = Split-Path -Parent $current }
        if ($dialog.ShowDialog($script:Ui.Form) -eq 'OK') { $field.Text = $dialog.FileName }
    } else {
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = 'Selecciona la carpeta'
        $dialog.ShowNewFolderButton = $true
        if (Test-Folder $current) { $dialog.SelectedPath = $current }
        if ($dialog.ShowDialog($script:Ui.Form) -eq 'OK') { $field.Text = $dialog.SelectedPath }
    }
    $dialog.Dispose()
}

function Open-FieldFolder([string]$Key) {
    $path = $script:Ui.Fields[$Key].Text.Trim().Trim('"')
    if (Test-Folder $path) { Open-OutputFolder $path }
    else { Set-StatusText $script:Ui.FieldStatus[$Key] 'error' 'Error: la carpeta no existe, no se puede abrir.' }
}

function Test-FieldTool([string]$Key) {
    $path = Find-Tool $script:Ui.Fields[$Key].Text.Trim().Trim('"')
    $label = $script:Ui.FieldStatus[$Key]
    if (-not $path) { Set-StatusText $label 'error' 'Error: no se encontró el ejecutable.'; return }
    try {
        $line = & $path -version 2>&1 | Select-Object -First 1
        Set-StatusText $label 'ok' "Correcto: $line"
    } catch {
        Set-StatusText $label 'error' "Error al ejecutarlo: $($_.Exception.Message)"
    }
}

function Find-ToolsAutomatically {
    $messages = @()
    foreach ($pair in @(@('FFmpeg', 'ffmpeg'), @('FFprobe', 'ffprobe'))) {
        $found = Find-ToolAutomatically $pair[1]
        if ($found) { $script:Ui.Fields[$pair[0]].Text = $found; $messages += "$($pair[0]): $found" }
        else { $messages += "$($pair[0]): no encontrado" }
    }
    [void](Show-Message ($messages -join "`n") 'OK' 'Information')
}

function Add-PathField($Table, [string]$Key, [string]$Caption, [string]$Kind) {
    $ui = $script:Ui
    $label = New-Label $Caption
    $box = New-TextBox "field_$Key" ($Caption -replace '&', '')
    $box.Add_TextChanged({ $script:Ui.Debounce.Stop(); $script:Ui.Debounce.Start() })
    $browse = New-Button 'Examinar...' "browse_$Key"
    $browse.Add_Click({ Select-FieldPath $this.Name.Substring(7) })
    if ($Kind -eq 'tool') {
        $extra = New-Button 'Probar' "test_$Key"
        $extra.Add_Click({ Test-FieldTool $this.Name.Substring(5) })
    } else {
        $extra = New-Button 'Abrir' "open_$Key"
        $extra.Add_Click({ Open-FieldFolder $this.Name.Substring(5) })
    }
    $status = New-Label '' 'status:muted'
    $status.Margin = New-Object System.Windows.Forms.Padding(0, 0, 8, 8)
    $status.AccessibleName = "Estado: $($Caption -replace '&', '')"
    Add-TableRow $Table @($label, $box, $browse, $extra) @(1, 1, 1, 1)
    Add-TableRow $Table @($null, $status) @(1, 3)
    $ui.Fields[$Key] = $box
    $ui.FieldStatus[$Key] = $status
    $ui.FieldKinds[$Key] = $Kind
}

function Add-RadioGroup($Table, [string]$Key, [string]$Caption, $Choices) {
    $ui = $script:Ui
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.AutoSize = $true
    $flow.WrapContents = $true
    $flow.AccessibleName = $Caption
    $group = @{}
    foreach ($choice in $Choices.Keys) {
        $radio = New-Object System.Windows.Forms.RadioButton
        $radio.Text = $Choices[$choice]
        $radio.AutoSize = $true
        $radio.Margin = New-Object System.Windows.Forms.Padding(0, 4, 16, 4)
        $radio.Add_CheckedChanged({
                if ($script:Ui.Loading -or -not $this.Checked) { return }
                Update-Theme
                Update-SettingsState
            })
        $flow.Controls.Add($radio)
        $group[$choice] = $radio
    }
    $ui.Radios[$Key] = $group
    Add-TableRow $Table @((New-Label $Caption), $flow) @(1, 3)
}

function Add-OptionCheck($Table, [string]$Key, [string]$Text) {
    $box = New-CheckBox $Text "check_$Key"
    $box.Add_CheckedChanged({ Update-SettingsState })
    $script:Ui.Checks[$Key] = $box
    Add-TableRow $Table @($box) @(4)
}

function New-SettingsPage {
    $ui = $script:Ui
    $page = New-Object System.Windows.Forms.TableLayoutPanel
    $page.Dock = 'Fill'
    $page.ColumnCount = 1
    [void]$page.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))

    $scroll = New-Object System.Windows.Forms.Panel
    $scroll.Dock = 'Fill'
    $scroll.AutoScroll = $true
    $scroll.Padding = New-Object System.Windows.Forms.Padding(16)
    $stack = New-Table 1
    $stack.Dock = 'Top'
    [void]$stack.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
    $scroll.Controls.Add($stack)
    Add-PageRow $stack (New-Label 'Configuración' 'title') 1 'AutoSize' 0

    $paths = New-Section 'Rutas'
    Add-PathField $paths.Table 'VideoDir' 'Carpeta de &videos' 'folder'
    Add-PathField $paths.Table 'CoverDir' 'Carpeta de &portadas' 'folder'
    Add-PathField $paths.Table 'OutputDir' 'Carpeta de sa&lida' 'folder'
    Add-PathField $paths.Table 'FFmpeg' 'Ejecutable &FFmpeg' 'tool'
    Add-PathField $paths.Table 'FFprobe' 'Ejecutable FFpro&be' 'tool'
    $detect = New-Button 'Detectar FFmpeg y FFprobe automáticamente' 'detect_tools'
    $detect.Add_Click({ Find-ToolsAutomatically })
    Add-TableRow $paths.Table @($null, $detect) @(1, 3)
    Add-PageRow $stack $paths.Group 1 'AutoSize' 0

    $output = New-Section 'Salida'
    $suffixBox = New-TextBox 'field_OutputSuffix' 'Sufijo de salida'
    $suffixBox.Add_TextChanged({ $script:Ui.Debounce.Stop(); $script:Ui.Debounce.Start() })
    $ui.Fields['OutputSuffix'] = $suffixBox
    Add-TableRow $output.Table @((New-Label 'S&ufijo del archivo'), $suffixBox) @(1, 3)
    Add-OptionCheck $output.Table 'Overwrite' 'Sobrescribir archivos existentes (si está desactivado se crea un nombre numerado)'
    Add-OptionCheck $output.Table 'AutoOpen' 'Abrir la carpeta de salida al terminar'
    Add-OptionCheck $output.Table 'ConfirmBeforeProcess' 'Pedir confirmación antes de procesar'
    Add-PageRow $stack $output.Group 1 'AutoSize' 0

    $appearance = New-Section 'Apariencia'
    Add-RadioGroup $appearance.Table 'Theme' 'Tema' $script:ThemeNames
    $size = New-Object System.Windows.Forms.NumericUpDown
    $size.Minimum = 9
    $size.Maximum = 14
    $size.AccessibleName = 'Tamaño de texto'
    $size.Anchor = 'Left'
    $size.Add_ValueChanged({
            if ($script:Ui.Loading) { return }
            Update-Theme
            Update-SettingsState
        })
    $ui.FontSize = $size
    Add-TableRow $appearance.Table @((New-Label 'Tamaño de texto'), $size) @(1, 3)
    Add-TableRow $appearance.Table @((New-Label 'Los cambios de tema y tamaño se previsualizan al momento; pulsa Aplicar para conservarlos. En modo de alto contraste de Windows se usan los colores del sistema.' 'muted' 700)) @(4)
    Add-PageRow $stack $appearance.Group 1 'AutoSize' 0

    $startup = New-Section 'Inicio y guardado'
    $remember = New-CheckBox 'Recordar mi configuración la próxima vez que abra el programa' 'check_Remember'
    $remember.Add_CheckedChanged({ Update-SettingsState })
    $ui.Remember = $remember
    Add-TableRow $startup.Table @($remember) @(4)
    Add-TableRow $startup.Table @((New-Label 'Activado: al abrir se carga la última configuración aplicada. Desactivado: el programa inicia con tus predeterminados (o los de fábrica) y los cambios solo valen en esta sesión.' 'muted' 700)) @(4)
    Add-RadioGroup $startup.Table 'StartMode' 'Al iniciar abrir' $script:StartModeNames
    Add-OptionCheck $startup.Table 'AutoLoadVideos' 'Cargar la lista de videos al abrir la interfaz gráfica'
    $defaultsFlow = New-Object System.Windows.Forms.FlowLayoutPanel
    $defaultsFlow.AutoSize = $true
    $defaultsFlow.WrapContents = $true
    $saveDefaults = New-Button 'Guardar valores actuales como mis predeterminados' 'defaults_save'
    $saveDefaults.Add_Click({ Save-AsUserDefaults })
    $loadDefaults = New-Button 'Cargar mis predeterminados' 'defaults_load'
    $loadDefaults.Add_Click({ Import-UserDefaults })
    $factory = New-Button 'Cargar valores de fábrica' 'defaults_factory'
    $factory.Add_Click({ Import-FactoryDefaults })
    foreach ($control in @($saveDefaults, $loadDefaults, $factory)) { $defaultsFlow.Controls.Add($control) }
    Add-TableRow $startup.Table @($defaultsFlow) @(4)
    $defaultsInfo = New-Label '' 'status:muted'
    $ui.DefaultsInfo = $defaultsInfo
    Add-TableRow $startup.Table @($defaultsInfo) @(4)
    $configPath = New-TextBox 'config_path' 'Ubicación del archivo de configuración'
    $configPath.ReadOnly = $true
    $configPath.Text = $script:ConfigPath
    $openConfig = New-Button 'Abrir carpeta' 'open_config'
    $openConfig.Add_Click({ Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $script:ConfigPath) })
    Add-TableRow $startup.Table @((New-Label 'Archivo de configuración'), $configPath, $openConfig) @(1, 1, 2)
    Add-PageRow $stack $startup.Group 1 'AutoSize' 0

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.AutoSize = $true
    $bar.Dock = 'Fill'
    $bar.Padding = New-Object System.Windows.Forms.Padding(16, 4, 16, 4)
    $bar.Tag = 'surface'
    $apply = New-Button '&Aplicar' 'apply' 'primary'
    $apply.Add_Click({ [void](Invoke-ApplySettings) })
    $discard = New-Button '&Descartar cambios' 'discard'
    $discard.Add_Click({ Undo-SettingsChanges })
    $state = New-Label '' 'status:muted'
    $state.Margin = New-Object System.Windows.Forms.Padding(8, 12, 0, 6)
    $state.AccessibleName = 'Estado de la configuración'
    foreach ($control in @($apply, $discard, $state)) { $bar.Controls.Add($control) }
    $ui.ApplyButton = $apply
    $ui.DiscardButton = $discard
    $ui.StateLabel = $state

    Add-PageRow $page $scroll 1 'Percent' 100
    Add-PageRow $page $bar 1 'AutoSize' 0
    return $page
}

function New-AboutPage {
    $page = New-Object System.Windows.Forms.TableLayoutPanel
    $page.Dock = 'Fill'
    $page.ColumnCount = 1
    $page.Padding = New-Object System.Windows.Forms.Padding(16)
    [void]$page.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
    Add-PageRow $page (New-Label "VHS COVER MANAGER $script:AppVersion" 'title') 1 'AutoSize' 0
    Add-PageRow $page (New-Label 'Inserta portadas PNG en tus videos MP4 con FFmpeg, sin recodificar audio ni video. Los originales nunca se modifican.' 'normal' 760) 1 'AutoSize' 0
    Add-PageRow $page (New-Label 'Atajos de teclado' 'normal') 1 'AutoSize' 0
    Add-PageRow $page (New-Label "Ctrl+1  Procesar`nCtrl+2  Metadatos`nCtrl+3  Configuración`nCtrl+4  Acerca de`nCtrl+S  Aplicar configuración (en la pantalla Configuración)`nSuprimir  Quitar los videos seleccionados de la lista`nAlt + letra subrayada  Activar el botón o campo correspondiente" 'muted' 760) 1 'AutoSize' 0
    Add-PageRow $page (New-Label "Configuración guardada en:`n$script:ConfigPath" 'muted' 760) 1 'AutoSize' 0
    return $page
}

function Show-Page([string]$Name) {
    $ui = $script:Ui
    foreach ($key in $ui.PageOrder) {
        $ui.Pages[$key].Visible = ($key -eq $Name)
        $ui.Nav[$key].Tag = if ($key -eq $Name) { 'nav-active' } else { 'nav' }
    }
    $ui.CurrentPage = $Name
    Update-Theme
    if ($Name -eq 'Metadata' -and -not $ui.MetaPath.Text) {
        $selected = @(Get-SelectedVideoPaths)
        if ($selected.Count -eq 1) { $ui.MetaPath.Text = $selected[0] }
    }
    $target = switch ($Name) {
        'Process' { $ui.List }
        'Metadata' { $ui.MetaPath }
        'Settings' { $ui.Fields['VideoDir'] }
        default { $ui.Nav['About'] }
    }
    $target.Focus()
}

function Start-Gui {
    Enable-NativeHelpers
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $script:Ui = @{
        Fields = @{}; FieldStatus = @{}; FieldKinds = @{}; Checks = @{}; Radios = @{}
        Pages = @{}; Nav = @{}; PageOrder = @('Process', 'Metadata', 'Settings', 'About')
        MetaFields = @{}; MetaOriginal = @{}; MetaLoadedPath = ''
        Busy = $false; Loading = $true; CurrentPage = 'Process'; BusyControls = @()
    }
    $ui = $script:Ui
    $script:VideoPaths = New-Object System.Collections.Generic.List[string]
    $script:CancelRequested = $false
    $script:Palette = Get-Palette $script:Cfg['Theme']

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "$script:AppName $script:AppVersion"
    $form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $form.AutoScaleMode = 'Dpi'
    $form.Size = New-Object System.Drawing.Size(1020, 760)
    $form.MinimumSize = New-Object System.Drawing.Size(880, 620)
    $form.StartPosition = 'CenterScreen'
    $form.KeyPreview = $true
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $ui.Form = $form

    $ui.Debounce = New-Object System.Windows.Forms.Timer
    $ui.Debounce.Interval = 350
    $ui.Debounce.Add_Tick({ $script:Ui.Debounce.Stop(); Update-SettingsState })

    $root = New-Object System.Windows.Forms.TableLayoutPanel
    $root.Dock = 'Fill'
    $root.ColumnCount = 2
    [void]$root.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
    [void]$root.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))

    $navPanel = New-Object System.Windows.Forms.FlowLayoutPanel
    $navPanel.Dock = 'Fill'
    $navPanel.FlowDirection = 'TopDown'
    $navPanel.WrapContents = $false
    $navPanel.AutoSize = $true
    $navPanel.Padding = New-Object System.Windows.Forms.Padding(10, 16, 10, 10)
    $navPanel.Tag = 'surface'
    $ui.NavPanel = $navPanel
    $navTitles = @{ Process = 'Procesar'; Metadata = 'Metadatos'; Settings = 'Configuración'; About = 'Acerca de' }
    $navKeys = @{ Process = 'Ctrl+1'; Metadata = 'Ctrl+2'; Settings = 'Ctrl+3'; About = 'Ctrl+4' }
    foreach ($key in $ui.PageOrder) {
        $button = New-Button $navTitles[$key] "nav_$key" 'nav'
        $button.MinimumSize = New-Object System.Drawing.Size(170, 40)
        $button.TextAlign = 'MiddleLeft'
        $button.AccessibleName = $navTitles[$key]
        $button.AccessibleDescription = "Atajo $($navKeys[$key])"
        $button.Add_Click({ if (-not $script:Ui.Busy) { Show-Page $this.Name.Substring(4) } })
        $navPanel.Controls.Add($button)
        $ui.Nav[$key] = $button
    }

    $content = New-Object System.Windows.Forms.Panel
    $content.Dock = 'Fill'
    $ui.Pages['Settings'] = New-SettingsPage
    $ui.Pages['Metadata'] = New-MetadataPage
    $ui.Pages['Process'] = New-ProcessPage
    $ui.Pages['About'] = New-AboutPage
    foreach ($key in $ui.PageOrder) { $content.Controls.Add($ui.Pages[$key]) }

    $root.Controls.Add($navPanel, 0, 0)
    $root.Controls.Add($content, 1, 0)
    $form.Controls.Add($root)

    $ui.Remember.Checked = [bool]$script:Store.Remember
    Import-SettingsToControls $script:Cfg
    Update-DefaultsInfo
    $ui.Loading = $false
    Update-SettingsState
    Set-StatusText $ui.StateLabel 'muted' 'Sin cambios pendientes.'
    foreach ($key in $ui.PageOrder) { $ui.Pages[$key].Visible = ($key -eq 'Process') }
    $ui.Nav['Process'].Tag = 'nav-active'
    Update-Theme

    $tips = New-Object System.Windows.Forms.ToolTip
    $tips.SetToolTip($ui.Nav['Process'], 'Insertar portadas (Ctrl+1)')
    $tips.SetToolTip($ui.Nav['Metadata'], 'Consultar y editar metadatos (Ctrl+2)')
    $tips.SetToolTip($ui.Nav['Settings'], 'Rutas, salida, tema y guardado (Ctrl+3)')
    $tips.SetToolTip($ui.Nav['About'], 'Información y atajos (Ctrl+4)')
    $tips.SetToolTip($ui.Remember, 'Si lo desactivas, el programa inicia con tus predeterminados')
    $ui.Tips = $tips

    $form.Add_KeyDown({
            param($sender, $e)
            if (-not $e.Control -or $script:Ui.Busy) { return }
            $handled = $true
            switch ($e.KeyCode.ToString()) {
                'D1' { Show-Page 'Process' }
                'D2' { Show-Page 'Metadata' }
                'D3' { Show-Page 'Settings' }
                'D4' { Show-Page 'About' }
                'S' {
                    if ($script:Ui.CurrentPage -eq 'Settings' -and $script:Ui.ApplyButton.Enabled) { [void](Invoke-ApplySettings) }
                }
                default { $handled = $false }
            }
            if ($handled) { $e.SuppressKeyPress = $true; $e.Handled = $true }
        })
    $form.Add_Shown({
            Set-TitleBarMode ($script:Palette.Name -eq 'Dark')
            if ($script:Cfg['AutoLoadVideos']) { Import-VideoFolder }
            $script:Ui.List.Focus()
        })
    $form.Add_FormClosing({
            param($sender, $e)
            if ($script:Ui.Busy) {
                [void](Show-Message 'Hay un proceso en curso. Cancélalo antes de cerrar.' 'OK' 'Warning')
                $e.Cancel = $true
                return
            }
            if (Test-SettingsDirty) {
                $answer = Show-Message 'Hay cambios de configuración sin aplicar. ¿Aplicarlos antes de salir?' 'YesNoCancel' 'Question'
                if ($answer -eq 'Cancel') { $e.Cancel = $true }
                elseif ($answer -eq 'Yes' -and -not (Invoke-ApplySettings)) { $e.Cancel = $true }
            }
        })
    [void]$form.ShowDialog()
    $ui.Debounce.Dispose()
    $form.Dispose()
}

function Start-GuiSafely {
    try {
        Start-Gui
    } catch {
        [void][System.Windows.Forms.MessageBox]::Show("No se pudo abrir la interfaz gráfica.`n`n$($_.Exception.Message)", $script:AppName, 'OK', 'Error')
    }
}

$script:ConfigPath = Resolve-ConfigPath
$script:Store = Read-ConfigFile
$script:Cfg = Get-StartupSettings

if ($script:ConfigWarning) { Write-Host $script:ConfigWarning -ForegroundColor Yellow }

if ($Gui -or ((-not $Consola) -and $script:Cfg['StartMode'] -eq 'Gui')) {
    Start-GuiSafely
} else {
    Start-Console
}
