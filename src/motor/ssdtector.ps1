# ssdtector - crea pendrives de instalación de Windows que revisan el SSD al arrancar.
# Lo usa la aplicación (con -Gui) y también queda en el pendrive, con menú propio.
param(
    [ValidateSet('Menu', 'Crear', 'Preparar', 'Pendientes', 'Buscar', 'Quitar', 'Discos', 'Soltar')][string]$Accion = 'Menu',
    [string]$Fuente,          # Crear: 11, 10 o la ruta de un ISO; Soltar: el ISO que se desmonta, si hay
    [string]$Idioma = 'es-mx',
    [int]$Disco = -1,         # Crear: número del disco USB que se borrará
    [string]$Serie,           # Crear: UniqueId del disco; evita borrar otro si cambió la numeración
    [string]$Trabajo,         # carpeta para descargas y temporales
    [switch]$Conservar,       # guarda la descarga para el próximo pendrive
    [switch]$Gui,             # avance en formato "@P|porcentaje|texto" y sin preguntas
    [switch]$DiscoVirtual,    # solo pruebas: acepta un VHD en vez de un USB
    [string]$Unidad,          # letra del pendrive, p. ej. E
    [string]$Id,              # para Buscar: PCI\VEN_8086&DEV_467F
    [string]$Imagen           # solo pruebas: trabaja sobre esta copia de boot.wim
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'
$Base = $PSScriptRoot
if ($Gui) { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false }
$Wimlib = Join-Path $Base 'tools\wimlib-imagex.exe'
$Catalogo = 'https://www.catalog.update.microsoft.com'

# Drivers que lleva todo pendrive. Se bajan de Microsoft; cada uno cubre su familia.
$DriversBase = [ordered]@{
    # El más nuevo primero: suele cubrir a los cuatro siguientes y ya no se descargan.
    'PCI\VEN_8086&DEV_AD0B' = 'Intel VMD (Core Ultra 200S)'
    'PCI\VEN_8086&DEV_7D0B' = 'Intel VMD (Core Ultra serie 1)'
    'PCI\VEN_8086&DEV_A77F' = 'Intel VMD (13ª y 14ª gen)'
    'PCI\VEN_8086&DEV_467F' = 'Intel VMD (12ª a 14ª gen)'
    'PCI\VEN_8086&DEV_9A0B' = 'Intel VMD (11ª gen)'
    'PCI\VEN_8086&DEV_B06F' = 'Intel VMD (Panther Lake)'
    'PCI\VEN_8086&DEV_43D6' = 'Intel RST en modo RAID/Optane'
    'PCI\VEN_1022&DEV_B000' = 'AMD RAID'
}
$ProductosMct = @{ '11' = 'https://go.microsoft.com/fwlink?linkid=2156292'; '10' = 'https://go.microsoft.com/fwlink/?LinkId=841361' }

$script:ultimo = ''
function Show-Avance([double]$Pct, [string]$Texto) {
    $p = [int][math]::Max([double]0, [math]::Min([double]100, $Pct)); $clave = "$p|$Texto"
    if ($clave -eq $script:ultimo) { return }
    $anterior = $script:ultimo; $script:ultimo = $clave
    if ($Gui) { [Console]::Out.WriteLine("@P|$clave") }
    elseif ($anterior -notlike "*|$Texto") { Write-Host "  [$p %] $Texto" }
}

function Invoke-Wim {
    $viejo = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $salida = & $Wimlib @args 2>&1
    $codigo = $LASTEXITCODE; $ErrorActionPreference = $viejo
    if ($codigo) { throw "wimlib falló ($codigo): $(($salida | Select-Object -Last 3) -join ' ')" }
    $salida
}

# Igual que Invoke-Wim, pero convierte su porcentaje en avance.
function Invoke-WimAvance([double]$Desde, [double]$Hasta, [string]$Texto) {
    $viejo = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; $cola = @()
    & $Wimlib @args 2>&1 | ForEach-Object {
        if ("$_" -match '\((\d+)%\)') { Show-Avance ($Desde + ($Hasta - $Desde) * [int]$Matches[1] / 100) $Texto } elseif ("$_".Trim()) { $cola = @($cola + "$_")[-3..-1] }
    }
    $codigo = $LASTEXITCODE; $ErrorActionPreference = $viejo
    if ($codigo) { throw "wimlib falló ($codigo): $($cola -join ' ')" }
}

function Select-Pendrive {
    if ($Unidad) { $l = $Unidad.Trim(':\ ').ToUpper() }
    else {
        $lista = @(Get-Disk | Where-Object BusType -eq 'USB' | Get-Partition -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveLetter -and (Test-Path "$($_.DriveLetter):\sources\boot.wim") })
        if (-not $lista) { throw 'No encontré un pendrive de instalación de Windows con letra asignada. Si está conectado, revisa en Administración de discos que no esté "Sin conexión".' }
        if ($lista.Count -eq 1) { $l = "$($lista[0].DriveLetter)" }
        else { $l = (Read-Host "Hay varios pendrives ($($lista.DriveLetter -join ', ')). ¿Cuál letra?").Trim(':\ ').ToUpper() }
    }
    if ($l -notmatch '^[A-Z]$' -or -not (Test-Path "${l}:\sources\boot.wim")) { throw "La unidad '$l' no es un instalador de Windows." }
    $disco = Get-Partition -DriveLetter $l | Get-Disk
    if ($disco.BusType -ne 'USB') { throw "La unidad ${l}: no es USB." }
    if ($disco.IsReadOnly) {
        if (-not $Gui -and (Read-Host "El pendrive ${l}: ($($disco.FriendlyName)) está marcado como solo lectura. ¿Quitar esa marca? (S/N)") -ne 'S') { throw 'Cancelado.' }
        Set-Disk -Number $disco.Number -IsReadOnly $false
    }
    "${l}:"
}

# Índice de Windows Setup dentro de boot.wim (normalmente 2).
function Get-IndiceSetup([string]$Wim) {
    $linea = Invoke-Wim info $Wim | Where-Object { $_ -match '^Boot Index:\s+(\d+)' } | Select-Object -First 1
    if ("$linea" -match '(\d+)\s*$' -and [int]$Matches[1] -gt 0) { [int]$Matches[1] } else { 2 }
}

# IDs de disco que el instalador reconoce sin ayuda, leídos de su propio boot.wim.
function Export-Incluidos([string]$Wim, [int]$Indice, [string]$Destino, [string]$Temp) {
    $dir = Join-Path $Temp 'inf'; New-Item -ItemType Directory -Force $dir | Out-Null
    # Por lista: como argumento, el comodín se expandiría con los INF de este PC.
    $patron = Join-Path $Temp 'patron.txt'; [IO.File]::WriteAllText($patron, '/Windows/INF/*.inf')
    Invoke-Wim extract $Wim $Indice "@$patron" "--dest-dir=$dir" --no-acls | Out-Null
    $ids = foreach ($f in Get-ChildItem $dir -Recurse -Filter *.inf) {
        $t = [IO.File]::ReadAllText($f.FullName)
        if ($t -notmatch '(?im)^\s*Class\s*=\s*"?(SCSIAdapter|HDC|SDHost)\b') { continue }
        foreach ($m in [regex]::Matches($t, '(?im)^[^;\r\n=]+=[^;\r\n,]+,([^;\r\n]*(?:PCI|ACPI)\\[^;\r\n]+)')) {
            $m.Groups[1].Value -split ',' | ForEach-Object { $_.Trim(' ', "`t", '"') } | Where-Object { $_ -match '^(PCI|ACPI)\\' }
        }
    }
    $ids = @($ids | Sort-Object -Unique)
    if ($ids -notcontains 'PCI\CC_010802') { throw 'No pude leer la lista de drivers de fábrica del instalador.' }
    [IO.File]::WriteAllLines($Destino, $ids)
    $ids.Count
}

# Deja en $Temp una copia de boot.wim que ejecuta el detector antes de Setup.
function New-BootWim([string]$Origen, [string]$Temp) {
    $wim = Join-Path $Temp 'boot.wim'
    if ($Origen -ne $wim) { Copy-Item -LiteralPath $Origen $wim }
    (Get-Item $wim).IsReadOnly = $false
    if (-not ((Invoke-Wim info $wim) -match '^Architecture:\s+x86_64')) { throw 'Solo sirve para Windows de 64 bits (x64).' }
    $i = Get-IndiceSetup $wim
    $contenido = Invoke-Wim dir $wim $i
    $yaEsta = [bool]($contenido -match '^\\ssdtector\\ssdtector\.exe$')
    if (-not $yaEsta -and ($contenido -match '^\\Windows\\System32\\winpeshl\.ini$')) { throw 'Este instalador ya tiene un arranque personalizado (winpeshl.ini). No lo modifico.' }
    $inc = Join-Path $Temp 'incluidos.txt'; $n = Export-Incluidos $wim $i $inc $Temp
    Write-Host "Este Windows reconoce $n controladores de fábrica."
    $ini = Join-Path $Temp 'winpeshl.ini'
    [IO.File]::WriteAllText($ini, "[LaunchApps]`r`n%SYSTEMDRIVE%\ssdtector\ssdtector.exe, --setup`r`n%SYSTEMDRIVE%\setup.exe`r`n")
    $ordenes = @("add '$Base\ssdtector.exe' /ssdtector/ssdtector.exe", "add '$inc' /ssdtector/incluidos.txt", "add '$ini' /Windows/System32/winpeshl.ini")
    $viejo = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $r = $ordenes | & $Wimlib update $wim $i --no-acls 2>&1; $c = $LASTEXITCODE; $ErrorActionPreference = $viejo
    if ($c) { throw "No se pudo modificar boot.wim: $($r | Select-Object -Last 2)" }
    Invoke-Wim verify $wim | Out-Null
    [pscustomobject]@{ Wim = $wim; Incluidos = $inc; YaEsta = $yaEsta }
}

# Baja los drivers base que falten en la biblioteca. Devuelve los que no se pudieron.
function Update-Biblioteca([string]$Biblioteca, [double]$Desde, [double]$Hasta) {
    New-Item -ItemType Directory -Force $Biblioteca | Out-Null
    $k = 0
    foreach ($x in $DriversBase.Keys) {
        Show-Avance ($Desde + ($Hasta - $Desde) * $k++ / $DriversBase.Count) 'Descargando drivers de disco desde Microsoft'
        if (Find-EnBiblioteca $x $Biblioteca) { continue }
        $ok = $false
        try { $ok = Get-Driver $x $Biblioteca } catch { Write-Host "  $($_.Exception.Message)" }
        if (-not $ok) { $DriversBase[$x] }
    }
}

function Find-EnBiblioteca([string]$HwId, [string]$Biblioteca) {
    $texto = [regex]::Escape($HwId)
    Get-ChildItem $Biblioteca -Recurse -Filter *.inf -ErrorAction SilentlyContinue |
        Where-Object { [IO.File]::ReadAllText($_.FullName) -match "(?im)^[^;\r\n]*$texto" } | Select-Object -First 1
}

# Copia al pendrive el detector, los drivers y las herramientas.
function Copy-Ssdtector([string]$U, [string]$Incluidos, [string]$Biblioteca) {
    $dest = "$U\ssdtector"; New-Item -ItemType Directory -Force "$dest\informes", "$dest\drivers", "$dest\tools" | Out-Null
    Copy-Item "$Biblioteca\*" "$dest\drivers" -Recurse -Force
    Copy-Item "$Base\tools\*" "$dest\tools" -Recurse -Force
    foreach ($x in 'ssdtector.exe', 'ssdtector.ps1', 'ssdtector.cmd') { if ("$Base" -ne $dest) { Copy-Item "$Base\$x" $dest -Force } }
    Copy-Item $Incluidos "$dest\incluidos.txt" -Force
    Copy-Item "$Base\ssdtector.exe" "$U\ssdtector.exe" -Force
}

function Get-Biblioteca([string]$Temp) {
    $b = Join-Path $Temp 'drivers'; New-Item -ItemType Directory -Force $b | Out-Null
    if (Test-Path "$Base\drivers") { Copy-Item "$Base\drivers\*" $b -Recurse -Force }
    $b
}

function Write-Faltantes($Faltan) {
    foreach ($x in $Faltan) { Write-Host "AVISO: no se pudo descargar el driver $x. El detector avisará si el equipo lo necesita." -ForegroundColor Yellow }
}

# Agrega el detector a un pendrive de instalación que ya existe, sin borrar nada.
function Invoke-Preparar {
    $u = if ($Imagen) { $null } else { Select-Pendrive }
    $origen = if ($Imagen) { $Imagen } else { "$u\sources\boot.wim" }
    $temp = New-Temporal
    try {
        Show-Avance 5 'Agregando el detector al arranque'
        $b = New-BootWim $origen $temp
        if ($Imagen) { Copy-Item $b.Wim $Imagen -Force; Copy-Item $b.Incluidos (Join-Path (Split-Path $Imagen) 'incluidos.txt') -Force; return }
        $bib = Get-Biblioteca $temp
        if (Test-Path "$u\ssdtector\drivers") { Copy-Item "$u\ssdtector\drivers\*" $bib -Recurse -Force }
        $faltan = @(Update-Biblioteca $bib 35 55)

        Show-Avance 55 'Copiando al pendrive'
        $dest = "$u\ssdtector"; New-Item -ItemType Directory -Force $dest | Out-Null
        $libre = (Get-Volume -DriveLetter $u[0]).SizeRemaining
        if ($libre -lt (Get-Item $b.Wim).Length + 60MB) { throw 'No hay espacio suficiente en el pendrive (se necesita cerca de 1 GB libre).' }
        Copy-Item $b.Wim "$u\sources\boot.nuevo"
        if ((Get-FileHash "$u\sources\boot.nuevo").Hash -ne (Get-FileHash $b.Wim).Hash) { Remove-Item "$u\sources\boot.nuevo"; throw 'La copia al pendrive salió dañada; boot.wim quedó como estaba.' }
        Copy-Ssdtector $u $b.Incluidos $bib
        if ($b.YaEsta) { Remove-Item "$u\sources\boot.wim" -Force } else { Move-Item "$u\sources\boot.wim" "$dest\boot.wim.original" -Force }
        Move-Item "$u\sources\boot.nuevo" "$u\sources\boot.wim"
        Write-VolumeCache -DriveLetter $u[0]
        Write-Faltantes $faltan
        Show-Avance 100 "Listo: el pendrive $u revisará el disco al arrancar"
    } finally { Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue }
}

# ---------- Crear un pendrive desde cero ----------

function New-Temporal {
    $raiz = if ($Trabajo) { $Trabajo } else { $env:TEMP }
    $t = Join-Path $raiz "ssdtector_$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Force $t | Out-Null; $t
}

function Get-DiscosUsb {
    $medios = @{}; Get-CimInstance Win32_DiskDrive | ForEach-Object { $medios[[int]$_.Index] = "$($_.MediaType)" }
    foreach ($d in Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsBoot -and -not $_.IsSystem -and $_.Size -gt 0 }) {
        $letras = @($d | Get-Partition -ErrorAction SilentlyContinue | Where-Object { "$($_.DriveLetter)" -match '[A-Z]' } | ForEach-Object { "$($_.DriveLetter):" })
        [pscustomobject]@{ Numero = $d.Number; Serie = "$($d.UniqueId)".Trim(); Nombre = "$($d.FriendlyName)".Trim(); Bytes = $d.Size
            Extraible = [int]($medios[[int]$d.Number] -match 'Removable'); Letras = $letras -join ' '
            Instalador = "$($letras | Where-Object { Test-Path "$_\sources\boot.wim" } | Select-Object -First 1)" }
    }
}

# Única puerta antes de borrar: confirma que sigue siendo el mismo USB.
function Assert-DiscoBorrable {
    $d = Get-Disk -Number $Disco -ErrorAction Stop
    $buses = @('USB'); if ($DiscoVirtual) { $buses += 'File Backed Virtual' }
    if ($buses -notcontains $d.BusType) { throw "El disco $Disco no es USB. No lo toco." }
    if ($d.IsBoot -or $d.IsSystem) { throw "El disco $Disco contiene el Windows de este PC. No lo toco." }
    if (-not $Serie -or "$($d.UniqueId)".Trim() -ne $Serie.Trim()) { throw 'El pendrive cambió desde que lo elegiste. Actualiza la lista y elígelo de nuevo.' }
    if ($d.Size -lt 7GB) { throw 'El pendrive es muy chico: se necesitan 8 GB o más.' }
    $d
}

function Get-LetraLibre {
    $usadas = @([IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name[0] }) + @(Get-ChildItem HKCU:\Network -ErrorAction SilentlyContinue | ForEach-Object { $_.PSChildName.ToUpper()[0] })
    foreach ($c in [char[]](69..90)) { if ($usadas -notcontains $c) { return "$c" } }
    throw 'No queda ninguna letra de unidad libre.'
}

# Descarga con reanudación; deja el archivo con su nombre final solo si la suma coincide.
function Get-Descarga([string]$Url, [string]$Destino, [long]$Bytes, [string]$Suma, [double]$Desde, [double]$Hasta) {
    $texto = 'Descargando Windows desde Microsoft'
    $parcial = "$Destino.parcial"
    if (-not (Test-Path $Destino)) {
        $libre = ([IO.DriveInfo](Split-Path $Destino -Qualifier)).AvailableFreeSpace
        $hay = if (Test-Path $parcial) { (Get-Item $parcial).Length } else { 0 }
        if ($hay -gt $Bytes) { Remove-Item $parcial; $hay = 0 }
        if ($hay -lt $Bytes) {
            if ($libre -lt $Bytes - $hay + 2GB) { throw "Falta espacio en $(Split-Path $Destino -Qualifier): se necesitan $([math]::Ceiling(($Bytes - $hay + 2GB) / 1GB)) GB libres." }
            $p = Start-Process "$env:SystemRoot\System32\curl.exe" -ArgumentList "-sSL --fail --retry 8 --retry-delay 5 --retry-connrefused -C - -o `"$parcial`" `"$Url`"" -NoNewWindow -PassThru
            $null = $p.Handle   # sin esto ExitCode queda vacío
            $t0 = Get-Date; $b0 = $hay
            try {
                while (-not $p.WaitForExit(1000)) {
                    $n = if (Test-Path $parcial) { ([IO.FileInfo]$parcial).Length } else { 0 }
                    $vel = ($n - $b0) / [math]::Max([double]1, ((Get-Date) - $t0).TotalSeconds)
                    $resta = if ($vel -gt 50KB) { " - quedan $([math]::Ceiling(($Bytes - $n) / $vel / 60)) min" } else { '' }
                    Show-Avance ($Desde + ($Hasta - $Desde) * $n / $Bytes) ('{0} ({1:N1} de {2:N1} GB{3})' -f $texto, ($n / 1GB), ($Bytes / 1GB), $resta)
                }
            } finally { if (-not $p.HasExited) { $p.Kill() } }
            if ($p.ExitCode) { throw "La descarga se cortó (curl $($p.ExitCode)). Vuelve a intentarlo: seguirá desde donde quedó." }
        }
        Move-Item $parcial $Destino
    }
    Show-Avance $Hasta 'Comprobando la descarga'
    $algoritmo = if ($Suma.Length -eq 64) { 'SHA256' } else { 'SHA1' }
    if ((Get-FileHash $Destino -Algorithm $algoritmo).Hash -ne $Suma) { Remove-Item $Destino; throw 'La descarga llegó dañada y la borré. Vuelve a intentarlo.' }
}

# Archivo de instalación que usa Media Creation Tool para esa versión e idioma.
function Get-Producto([string]$Version, [string]$Temp) {
    $cab = Join-Path $Temp 'products.cab'; $xml = Join-Path $Temp 'products.xml'
    $listo = $false
    if ($Version -eq '11') {
        # La misma consulta que hace Media Creation Tool; el enlace fijo de abajo queda atrasado.
        try {
            $r = Invoke-RestMethod 'https://fe3.delivery.mp.microsoft.com/UpdateMetadataService/updates/search/v1/bydeviceinfo' -Method Post -ContentType 'application/json' -TimeoutSec 60 `
                -Body '{"Products":"PN=Windows.Products.Cab.amd64&V=0.0.0.0","DeviceAttributes":"DUScan=1;OSVersion=10.0.26100.1"}'
            $a = @($r | ForEach-Object { $_.FileLocations } | Where-Object { $_.FileName -eq 'products.cab' })[0]
            if ($a.Url -notmatch '^https?://[\w.\-]+\.microsoft\.com/') { throw 'respuesta inesperada' }
            Invoke-WebRequest -UseBasicParsing $a.Url -OutFile $cab -TimeoutSec 60
            $suma = -join ([Convert]::FromBase64String($a.Digest) | ForEach-Object { $_.ToString('X2') })
            if ((Get-FileHash $cab -Algorithm SHA256).Hash -ne $suma) { throw 'catálogo dañado' }
            $listo = $true
        } catch { Write-Host "No se pudo consultar la versión más nueva ($($_.Exception.Message)); uso el catálogo anterior." }
    }
    if (-not $listo) { Invoke-WebRequest -UseBasicParsing $ProductosMct[$Version] -OutFile $cab -TimeoutSec 60 }
    & "$env:SystemRoot\System32\expand.exe" $cab $xml | Out-Null
    $doc = New-Object Xml.XmlDocument; $doc.Load($xml)
    $f = $doc.SelectNodes('//File') | Where-Object { $_.LanguageCode -eq $Idioma -and $_.Architecture -eq 'x64' -and $_.FileName -match 'CLIENTCONSUMER_RET' } | Select-Object -First 1
    if (-not $f) { throw "Microsoft no ofrece Windows $Version en $Idioma." }
    if ($f.FileName -notmatch '^[\w.\-]+\.esd$' -or $f.FilePath -notmatch '^https?://[\w.\-]+\.microsoft\.com/' -or "$($f.Sha256)$($f.Sha1)" -notmatch '^[0-9a-fA-F]{40,104}$') { throw 'El catálogo de Microsoft vino con datos inesperados.' }
    [pscustomobject]@{ Nombre = $f.FileName; Url = $f.FilePath; Bytes = [long]$f.Size; Suma = if ($f.Sha256) { $f.Sha256 } else { $f.Sha1 } }
}

# Copia una lista de archivos mostrando el avance.
function Copy-ConAvance($Pares, [double]$Desde, [double]$Hasta, [string]$Texto) {
    $total = [math]::Max([double]1, [double]($Pares | ForEach-Object { ([IO.FileInfo]$_.De).Length } | Measure-Object -Sum).Sum); $hecho = 0
    $buf = New-Object byte[] 4MB
    foreach ($p in $Pares) {
        [void][IO.Directory]::CreateDirectory((Split-Path $p.A))
        $e = [IO.File]::OpenRead($p.De); $s = $null
        try {
            $s = New-Object IO.FileStream $p.A, 'Create', 'Write', 'None', 65536
            while (($n = $e.Read($buf, 0, $buf.Length)) -gt 0) { $s.Write($buf, 0, $n); $hecho += $n; Show-Avance ($Desde + ($Hasta - $Desde) * $hecho / $total) $Texto }
            if ($s.Length -gt 50MB) { $s.Flush($true) }   # el resto se vacía al final, con Write-VolumeCache
        } finally { $e.Dispose(); if ($s) { $s.Dispose() } }
    }
}

# Programas de consola de Windows: responden en la página de códigos del sistema, no en UTF-8.
function Invoke-Consola([string]$Programa) {
    $antes = [Console]::OutputEncoding; $viejo = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { [Console]::OutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage); & "$env:SystemRoot\System32\$Programa" @args 2>&1 }
    finally { [Console]::OutputEncoding = $antes; $ErrorActionPreference = $viejo }
}

function Format-Pendrive([string]$Letra) {
    $d = Assert-DiscoBorrable
    $tam = if ($d.Size -gt 32GB) { ' size=32000' } else { '' }   # Windows no formatea FAT32 de más de 32 GB
    $guion = Join-Path $temp 'diskpart.txt'
    [IO.File]::WriteAllLines($guion, @("select disk $Disco", 'online disk noerr', 'attributes disk clear readonly noerr', 'clean', 'convert mbr noerr',
        "create partition primary$tam", 'active', "assign letter=$Letra"))
    $r = Invoke-Consola diskpart.exe /s $guion
    if ($LASTEXITCODE) { throw "No se pudo preparar el pendrive: $(($r | Where-Object { "$_".Trim() } | Select-Object -Last 4) -join ' ')" }
    foreach ($i in 1..20) { if (Get-Volume -DriveLetter $Letra -ErrorAction SilentlyContinue) { break }; Start-Sleep -Milliseconds 500 }
    if ((Get-Partition -DriveLetter $Letra).DiskNumber -ne $Disco) { throw 'La letra asignada no corresponde al pendrive.' }
    # Sin "format" de diskpart: en 26300 falla con FAT32 ("El parámetro no es correcto").
    try { Format-Volume -DriveLetter $Letra -FileSystem FAT32 -NewFileSystemLabel INSTALADOR -Force -Confirm:$false | Out-Null }
    catch {
        Write-Host "Format-Volume no pudo ($($_.Exception.Message)); uso format.com."
        $r = Invoke-Consola format.com "${Letra}:" /FS:FAT32 /Q /V:INSTALADOR /Y
        if ($LASTEXITCODE) { throw "No se pudo formatear el pendrive: $(($r | Where-Object { "$_".Trim() } | Select-Object -Last 3) -join ' ')" }
    }
    $v = Get-Volume -DriveLetter $Letra
    if ($v.FileSystem -ne 'FAT32' -or (Get-Partition -DriveLetter $Letra).DiskNumber -ne $Disco) { throw 'El pendrive no quedó formateado como corresponde.' }
}

# FAT32 no admite archivos de 4 GB: si la imagen no cabe entera se divide (.swm), y un .esd
# hay que convertirlo antes a .wim. Devuelve la ruta de la imagen lista para copiar o dividir.
function Get-Instalacion([string]$Origen, [bool]$EsMct, [double]$Desde, [double]$Hasta) {
    if (-not $EsMct -and ($Origen -notlike '*.esd' -or (Get-Item -LiteralPath $Origen).Length -lt 4GB)) { return $Origen }
    $raizTemp = Split-Path $temp -Qualifier; $pide = (Get-Item -LiteralPath $Origen).Length * 1.4
    if (([IO.DriveInfo]$raizTemp).AvailableFreeSpace -lt $pide) { throw "Falta espacio en ${raizTemp} se necesitan $([math]::Ceiling($pide / 1GB)) GB libres para preparar la imagen." }
    # El archivo de Microsoft trae el instalador en las imágenes 1 a 3 y las ediciones desde la 4.
    $n = [int]((Invoke-Wim info $Origen | Where-Object { $_ -match '^Image Count:' }) -replace '\D'); $primera = if ($EsMct) { 4 } else { 1 }
    if ($n -lt $primera) { throw 'La imagen de Windows no trae ninguna edición.' }
    $nuevo = Join-Path $temp 'install.wim'; $paso = ($Hasta - $Desde) / ($n - $primera + 1)
    for ($i = $primera; $i -le $n; $i++) {
        $a = $Desde + $paso * ($i - $primera)
        Invoke-WimAvance $a ($a + $paso) 'Preparando la imagen de Windows' export $Origen $i $nuevo --compress=LZX
    }
    $nuevo
}

function Copy-Instalacion([string]$Origen, [string]$U, [double]$Desde, [double]$Hasta) {
    $texto = 'Copiando Windows al pendrive'
    if ((Get-Item -LiteralPath $Origen).Length -lt 4GB) {
        Copy-ConAvance @([pscustomobject]@{ De = $Origen; A = "$U\sources\install$([IO.Path]::GetExtension($Origen))" }) $Desde $Hasta $texto
    } else { Invoke-WimAvance $Desde $Hasta $texto split $Origen "$U\sources\install.swm" 3800 }
}

function Invoke-Crear {
    [void](Assert-DiscoBorrable)
    if (-not $Trabajo) { $script:Trabajo = Join-Path $env:TEMP 'ssdtector' }
    New-Item -ItemType Directory -Force $Trabajo | Out-Null
    $temp = New-Temporal; $iso = $null; $letraIso = $null; $esd = $null
    try {
        # Todo lo que puede fallar por internet o por el archivo va antes de borrar el pendrive.
        if ($Fuente -eq '10' -or $Fuente -eq '11') {
            Show-Avance 0 'Consultando la versión disponible'
            $f = Get-Producto $Fuente $temp
            Write-Host "Windows $Fuente, $($f.Nombre)"
            $esd = Join-Path $Trabajo $f.Nombre
            Get-Descarga $f.Url $esd $f.Bytes $f.Suma 1 40
            Show-Avance 41 'Preparando los archivos de instalación'
            $medio = Join-Path $temp 'medio'
            Invoke-Wim apply $esd 1 $medio --no-acls --no-attributes | Out-Null
            Invoke-Wim export $esd 2 "$temp\boot.wim" --compress=LZX | Out-Null
            Invoke-Wim export $esd 3 "$temp\boot.wim" --compress=LZX --boot | Out-Null
            $bootWim = "$temp\boot.wim"; $instalar = $null
        } else {
            if (-not (Test-Path -LiteralPath $Fuente -PathType Leaf)) { throw "No encuentro el ISO: $Fuente" }
            Show-Avance 2 'Abriendo el ISO'
            $ruta = (Resolve-Path -LiteralPath $Fuente).ProviderPath
            # Si la persona ya lo tenía montado, se deja como estaba.
            if (-not (Get-DiskImage -ImagePath $ruta).Attached) {
                if ($Gui) { [Console]::Out.WriteLine("@M|$ruta") }   # la ventana lo desmonta si se cancela
                $iso = Mount-DiskImage -ImagePath $ruta -Access ReadOnly -PassThru
            }
            $vol = $null; foreach ($i in 1..20) { $vol = Get-DiskImage -ImagePath $ruta | Get-Volume -ErrorAction SilentlyContinue; if ($vol) { break }; Start-Sleep -Milliseconds 500 }
            if (-not $vol) { throw 'Windows no pudo abrir el ISO.' }
            $l = "$($vol.DriveLetter)".Trim([char]0, ' ')
            if (-not $l) { $l = Get-LetraLibre; $letraIso = "${l}:"; & "$env:SystemRoot\System32\mountvol.exe" $letraIso $vol.Path | Out-Null }
            $medio = "${l}:"
            $bootWim = "$medio\sources\boot.wim"
            $instalar = @("$medio\sources\install.wim", "$medio\sources\install.esd" | Where-Object { Test-Path $_ })[0]
            if (-not (Test-Path $bootWim) -or -not $instalar) { throw 'Ese ISO no es un instalador de Windows de 64 bits.' }
        }
        Show-Avance 43 'Agregando el detector al arranque'
        $b = New-BootWim $bootWim $temp
        $bib = Get-Biblioteca $temp
        $faltan = @(Update-Biblioteca $bib 45 48)

        # Tamaño que ocupará, antes de borrar.
        $archivos = @(Get-ChildItem -LiteralPath "$medio\" -Recurse -File -Force | Where-Object { $_.FullName -notmatch '\\sources\\(boot\.wim|install\.(wim|esd|swm))$' })
        $imagen = Get-Instalacion $(if ($esd) { $esd } else { $instalar }) ([bool]$esd) 48 60
        $bytes = ($archivos | Measure-Object Length -Sum).Sum + (Get-Item $b.Wim).Length + (Get-Item -LiteralPath $imagen).Length + 100MB
        $d = Assert-DiscoBorrable
        if ($bytes -gt [math]::Min([double]$d.Size, [double]32000MB) - 100MB) { throw "Esta versión necesita un pendrive de $([math]::Ceiling($bytes / 1e9) + 1) GB o más." }

        Show-Avance 61 'Formateando el pendrive'
        $letra = Get-LetraLibre; Format-Pendrive $letra; $u = "${letra}:"
        $largo = "$medio".TrimEnd('\').Length
        $pares = @($archivos | ForEach-Object { [pscustomobject]@{ De = $_.FullName; A = $u + $_.FullName.Substring($largo) } })
        $pares += [pscustomobject]@{ De = $b.Wim; A = "$u\sources\boot.wim" }
        Copy-ConAvance $pares 62 68 'Copiando el instalador al pendrive'
        Copy-Instalacion $imagen $u 68 97
        Show-Avance 97 'Copiando el detector y los drivers'
        Copy-Ssdtector $u $b.Incluidos $bib
        if (Test-Path "$u\boot\bootsect.exe") { & "$u\boot\bootsect.exe" /nt60 $u /force /mbr | Out-Null }
        Show-Avance 98 'Terminando de escribir en el pendrive'
        Write-VolumeCache -DriveLetter $letra
        foreach ($x in 'bootmgr', 'efi\boot\bootx64.efi', 'setup.exe', 'sources\boot.wim', 'ssdtector\ssdtector.exe') { if (-not (Test-Path "$u\$x")) { throw "El pendrive quedó incompleto: falta $x." } }
        if (-not (Get-ChildItem "$u\sources\install.*")) { throw 'El pendrive quedó incompleto: falta la imagen de Windows.' }
        if ($esd -and -not $Conservar) { Remove-Item $esd -Force }
        Write-Faltantes $faltan
        Show-Avance 100 "Listo: el pendrive $u ya sirve para instalar Windows"
    } finally {
        if ($letraIso) { & "$env:SystemRoot\System32\mountvol.exe" $letraIso /D | Out-Null }
        if ($iso) { Dismount-DiskImage -ImagePath $iso.ImagePath | Out-Null }
        Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-Quitar {
    $u = Select-Pendrive
    if (-not (Test-Path "$u\ssdtector\boot.wim.original")) { throw 'No está el boot.wim original en el pendrive.' }
    Remove-Item "$u\sources\boot.wim" -Force
    Move-Item "$u\ssdtector\boot.wim.original" "$u\sources\boot.wim"
    Get-ChildItem -LiteralPath "$u\`$WinPEDriver`$" -Filter 'ssdtector_*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force
    Remove-Item "$u\ssdtector.exe" -Force -ErrorAction SilentlyContinue
    Write-Host "Listo: $u arranca como antes. La carpeta $u\ssdtector quedó con tus informes; puedes borrarla." -ForegroundColor Green
}

# Busca un ID en el Catálogo de Microsoft Update y guarda el driver más nuevo que sirva.
function Get-Driver([string]$HwId, [string]$Biblioteca) {
    if ($HwId -notmatch '^PCI\\VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4}') { throw "ID no válido: $HwId" }
    $corto = $Matches[0]
    Write-Host "Buscando $corto en el catálogo de Microsoft..."
    $html = (Invoke-WebRequest -UseBasicParsing "$Catalogo/Search.aspx?q=$([uri]::EscapeDataString($corto))" -TimeoutSec 60).Content
    $filas = foreach ($m in [regex]::Matches($html, '(?s)<tr id="([0-9a-f-]{36})_R\d+".*?</tr>')) {
        $t = [Net.WebUtility]::HtmlDecode(($m.Value -replace '<[^>]+>', ' ')) -replace '\s+', ' '
        $v = @([regex]::Matches($t, '\b\d+\.\d+\.\d+\.\d+\b') | ForEach-Object { [version]$_.Value } | Sort-Object -Descending)
        if ($v) { [pscustomobject]@{ Uid = $m.Groups[1].Value; Version = $v[0]; Win11 = [int]($t -match 'Windows 11') } }
    }
    $prueba = @($filas | Sort-Object Win11, Version -Descending | Group-Object Version | ForEach-Object { $_.Group[0] } | Select-Object -First 5)
    foreach ($f in $prueba) {
        $temp = Join-Path $env:TEMP "ssdt_$([guid]::NewGuid().ToString('N'))"; New-Item -ItemType Directory $temp | Out-Null
        try {
            $cuerpo = @{ updateIDs = "[{""size"":0,""languages"":"""",""uidInfo"":""$($f.Uid)"",""updateID"":""$($f.Uid)""}]" }
            $d = (Invoke-WebRequest -UseBasicParsing "$Catalogo/DownloadDialog.aspx" -Method Post -Body $cuerpo -TimeoutSec 60).Content
            if ($d -notmatch "\.url = '(https?://[^'/]+\.(?:windowsupdate|microsoft)\.com/[^']+\.cab)'") { continue }
            Invoke-WebRequest -UseBasicParsing $Matches[1] -OutFile "$temp\d.cab" -TimeoutSec 300
            New-Item -ItemType Directory "$temp\x" | Out-Null; & "$env:SystemRoot\System32\expand.exe" "$temp\d.cab" '-F:*' "$temp\x" | Out-Null
            $inf = Get-ChildItem "$temp\x" -Recurse -Filter *.inf | Where-Object {
                $t = [IO.File]::ReadAllText($_.FullName); $t -match ('(?im)^[^;\r\n]*' + [regex]::Escape($corto)) -and $t -match '(?i)NTamd64' } | Select-Object -First 1
            if (-not $inf) { continue }
            $malas = @(Get-ChildItem $inf.DirectoryName -Filter *.cat | Where-Object { (Get-AuthenticodeSignature $_.FullName).Status -ne 'Valid' })
            if ($malas -or -not (Get-ChildItem $inf.DirectoryName -Filter *.cat)) { Write-Warning "$($f.Version): firma no válida, lo descarto."; continue }
            $nombre = "$($inf.BaseName)-$($f.Version)".ToLower(); $dest = Join-Path $Biblioteca $nombre
            New-Item -ItemType Directory -Force $dest | Out-Null; Copy-Item "$($inf.DirectoryName)\*" $dest -Recurse -Force
            Write-Host "  Guardado: $nombre" -ForegroundColor Green
            return $true
        } finally { Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Write-Warning "No encontré un driver para $corto. Búscalo en la página del fabricante del equipo."
    return $false
}

# Descarga lo que los informes del pendrive marcaron como faltante.
function Invoke-Pendientes {
    $raices = @(Get-PSDrive -PSProvider FileSystem | ForEach-Object { Join-Path $_.Root 'ssdtector' } | Where-Object { Test-Path "$_\informes" })
    $ids = @($raices | ForEach-Object { Get-ChildItem "$_\informes" -Filter *.txt } | Select-String 'ID_FALTANTE:\s*(\S+)' | ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object -Unique)
    if (-not $ids) { Write-Host 'No hay drivers pendientes en los informes.'; return }
    $bibs = @(@($raices | ForEach-Object { "$_\drivers" }) + "$Base\drivers" | Where-Object { Test-Path $_ } | Sort-Object -Unique)
    $mal = 0
    foreach ($x in $ids) { foreach ($b in $bibs) {
        if (Find-EnBiblioteca $x $b) { Write-Host "$x ya está en $b" } elseif (-not (Get-Driver $x $b)) { $mal++ }
    } }
    if ($mal) { throw 'Quedaron drivers sin encontrar; revisa el detalle.' }
    Show-Avance 100 'Listo: el pendrive ya tiene los drivers que faltaban'
}

try {
    if ($Accion -eq 'Menu') {
        Write-Host "`n SSDTECTOR`n`n 1) Agregar el detector a un pendrive de instalación`n 2) Buscar drivers pendientes (según los informes)`n 3) Buscar un driver por ID`n 4) Revisar este PC`n 5) Quitar ssdtector de un pendrive`n"
        switch (Read-Host ' Opción') {
            '1' { $Accion = 'Preparar' } '2' { $Accion = 'Pendientes' } '3' { $Accion = 'Buscar'; $Id = Read-Host ' ID (PCI\VEN_xxxx&DEV_xxxx)' }
            '4' { & "$Base\ssdtector.exe" --sin-pausa; return } '5' { $Accion = 'Quitar' } default { return }
        }
    }
    switch ($Accion) {
        'Crear' { Invoke-Crear } 'Discos' { ConvertTo-Json -Compress @(Get-DiscosUsb) } 'Preparar' { Invoke-Preparar } 'Pendientes' { Invoke-Pendientes } 'Quitar' { Invoke-Quitar }
        # Tras cancelar: el motor cortado no alcanzó a hacerlo.
        'Soltar' {
            if ($Fuente) { Dismount-DiskImage -ImagePath $Fuente | Out-Null }
            Get-ChildItem -LiteralPath $Trabajo -Directory -Filter 'ssdtector_*' | Remove-Item -Recurse -Force
        }
        'Buscar' { if (-not (Get-Driver $Id.Trim().ToUpper() "$Base\drivers")) { exit 2 } }
    }
} catch { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
