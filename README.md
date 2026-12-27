# ssdtector

Crea un pendrive de **Windows 10 u 11** que revisa el SSD antes de instalar y trae los drivers que suelen faltar.

Sirve para el clásico "No se encontraron unidades" del instalador: en muchos equipos con Intel VMD/RST o AMD RAID,
Windows no ve el SSD hasta que le cargas un driver. Con este pendrive:

- **Si el instalador ya ve el disco**, te lo dice y sigue solo.
- **Si falta un driver y el pendrive lo tiene**, lo deja preparado y el instalador lo carga.
- **Si falta uno que no tiene**, muestra el ID exacto y después lo puedes descargar con un clic.
- **Si no es problema de driver** (disco dañado, mal puesto o incompatible), también te lo dice.

![Ventana de ssdtector](docs/ventana.png)

## Usarlo

1. Descarga `ssdtector-pendrive.exe` desde [Releases](../../releases/latest) y ábrelo. Pide permiso de administrador.
2. Elige Windows 11 o Windows 10 y el idioma, o usa un ISO: el programa busca en tus discos los de Windows 10 y 11.
3. Elige el pendrive (16 GB para Windows 11, 8 GB para Windows 10) y presiona **Crear pendrive**. **Se borra todo lo que tenga.**
4. Arranca el equipo desde el pendrive como siempre.

¿Ya creaste el pendrive con Media Creation Tool? Elige **Ya tengo el pendrive de instalación**: agrega el detector y los drivers sin borrar nada.

El programa no tiene firma digital, así que Windows SmartScreen puede avisar al abrirlo: *Más información > Ejecutar de todas formas*.
Si prefieres no confiar en el `.exe`, puedes compilarlo tú; más abajo está cómo.

### Si faltó un driver

Conecta el pendrive a un PC con internet, abre el programa y presiona **Buscar drivers pendientes**.
Cada equipo revisado deja un informe en `ssdtector\informes`, que puedes leer con **Ver informes**.

### Requisitos

- Para crear el pendrive: Windows 10 (1803 o posterior) u 11 de 64 bits, internet y unos 20 GB libres en `C:` (se liberan al terminar).
- El pendrive instala Windows de 64 bits (x64) y arranca con UEFI o BIOS antigua.
- En pendrives de más de 32 GB se usa una partición de 32 GB, igual que Media Creation Tool.

## De dónde sale cada cosa

| Qué | Origen | Comprobación |
| --- | --- | --- |
| Windows | Servidores de Microsoft, con el mismo catálogo que usa Media Creation Tool | SHA-256 (Windows 11) o SHA-1 (Windows 10) publicado en ese catálogo |
| Drivers de disco | Catálogo de Microsoft Update | Firma digital del paquete |

El repositorio no incluye Windows ni drivers de terceros, y el programa no envía datos del equipo: solo consulta a Microsoft.
Necesitas tu propia licencia de Windows.

Drivers que descarga siempre: Intel VMD (11ª gen a Core Ultra 200 y Panther Lake), Intel RST en modo RAID/Optane y AMD RAID.
Para agregar otro a mano, copia la carpeta con el `.inf`, `.sys` y `.cat` dentro de `ssdtector\drivers` en el pendrive.

## Qué está probado

En máquina virtual, con pendrives creados por el programa:

| Prueba | Windows 10 22H2 | Windows 11 26H2 |
| --- | --- | --- |
| Descargar, verificar y crear el pendrive | Sí | Sí |
| Detectar un disco sin driver y dejar el driver preparado | Sí | Sí |
| Instalar en ese disco y arrancar después sin el pendrive | Sí | Sí |

El arranque se comprobó hasta la configuración inicial de Windows, no hasta el escritorio.
Además: creación desde un ISO de Windows 10, y arranque en UEFI y en BIOS antigua.
El disco "sin driver" es VirtIO, porque una máquina virtual no puede imitar Intel VMD ni AMD RAID.

En un equipo real: en un ASUS ZenBook UX325EA (Intel de 11ª gen, VMD `8086:9A0B`) el instalador no veía el SSD.
El detector preparó el driver `iaStorVD` 20.3.2.1007 y el disco apareció en el instalador de Windows 11.
Ese pendrive se preparó con una versión anterior a la aplicación, con el mismo método.

La versión 1.1.0 creó un pendrive físico (Kingston de 64 GB) desde un ISO de Windows 10; los archivos se compararon con el ISO y coinciden.

**Falta confirmar en hardware real** AMD RAID y otros modelos con Intel VMD o RST.

Si lo usas en un equipo que necesite driver, un [issue](../../issues) con el informe ayuda mucho.
Revísalo antes de publicarlo: incluye el modelo del equipo y de los discos.

## Cómo funciona

- `sources\boot.wim` recibe `ssdtector.exe` y un `winpeshl.ini` que lo ejecuta antes de `setup.exe`.
- El detector compara los controladores del equipo con los que ese Windows trae de fábrica, leídos de su propio `boot.wim`.
- El driver que falta se copia a `$WinPEDriver$` y Setup lo carga e instala. No se usa `drvload`: probado con 26100.10251,
  junto a `$WinPEDriver$` hace fallar a Setup (0x80070103) y solo deja un Windows que no arranca (0x7B).
- FAT32 no admite archivos de 4 GB o más; si la imagen de Windows no cabe, se divide en `install.swm`.

| Carpeta | Contenido |
| --- | --- |
| `src/app` | Ventana (C#, .NET Framework que ya viene con Windows) |
| `src/motor` | Descarga, formato y copia (PowerShell) |
| `src/detector` | Detector que corre en el instalador (C, sin dependencias) |
| `tools` | [wimlib](https://wimlib.net) |

## Compilar

```bat
python -m pip install ziglang
compilar.cmd
```

El resultado queda en `dist\ssdtector-pendrive.exe`. Para probar el detector sin tener el hardware:

```bat
dist\ssdtector.exe --sin-pausa --simular "PCI\VEN_8086&DEV_467F&CC_0104"
```

## Licencia

MIT para el código de este repositorio. `tools` contiene binarios sin modificar de wimlib (GPLv3/LGPLv3; licencias incluidas),
cuyo código fuente está en [wimlib.net](https://wimlib.net). Windows, Intel y AMD son marcas de sus dueños; este proyecto no tiene relación con ellos.
