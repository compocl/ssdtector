// ssdtector: dice si el instalador de Windows va a ver el SSD y qué driver falta.
// Funciona en Windows normal y dentro del instalador (WinPE), sin dependencias.
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winioctl.h>
#include <setupapi.h>
#include <cfgmgr32.h>
#include <shellapi.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

#define MAX_IDS 24
#define MAX_CTRL 32
#define MAX_DISCOS 32
#define MAX_INF 128
#define LARGO_ID 200

enum { GRIS = 7, VERDE = 10, CELESTE = 11, ROJO = 12, AMARILLO = 14, BLANCO = 15 };

typedef struct { wchar_t ruta[MAX_PATH], ver[64]; wchar_t (*ids)[LARGO_ID]; int n; } Inf;
typedef struct {
    wchar_t nombre[200], ids[MAX_IDS][LARGO_ID];
    int n, funciona, incluido, preparado, inf;   // inf = índice en la biblioteca, o -1
    ULONG problema;
} Ctrl;
typedef struct { wchar_t modelo[200]; ULONGLONG bytes; int bus; } Disco;

static Inf infs[MAX_INF];     static int nInfs;
static Inf incluidos;         // IDs que Windows trae de fábrica (incluidos.txt)
static Ctrl ctrls[MAX_CTRL];  static int nCtrls;
static Disco discos[MAX_DISCOS]; static int nDiscos;
static wchar_t dirExe[MAX_PATH], raizUsb[MAX_PATH], simulado[LARGO_ID];
static int enPE, modoSetup, sinPausa;
static wchar_t *informe; static size_t largoInforme;

static void di(int color, const wchar_t *fmt, ...) {
    wchar_t b[4096]; va_list a; va_start(a, fmt);
    _vsnwprintf(b, 4095, fmt, a); b[4095] = 0; va_end(a);
    HANDLE h = GetStdHandle(STD_OUTPUT_HANDLE); DWORD n, m;
    if (GetConsoleMode(h, &m)) {
        SetConsoleTextAttribute(h, (WORD)color);
        WriteConsoleW(h, b, (DWORD)wcslen(b), &n, NULL);
        SetConsoleTextAttribute(h, GRIS);
    } else {
        char u[12288]; int k = WideCharToMultiByte(CP_UTF8, 0, b, -1, u, sizeof u, NULL, NULL);
        if (k > 1) WriteFile(h, u, (DWORD)k - 1, &n, NULL);
    }
    size_t l = wcslen(b);
    wchar_t *p = realloc(informe, (largoInforme + l + 1) * sizeof(wchar_t));
    if (p) { informe = p; wcscpy(informe + largoInforme, b); largoInforme += l; }
}

static int existe(const wchar_t *p) { return GetFileAttributesW(p) != INVALID_FILE_ATTRIBUTES; }

// ---------- Lectura de INF ----------

static wchar_t *leerTexto(const wchar_t *ruta) {
    HANDLE f = CreateFileW(ruta, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    if (f == INVALID_HANDLE_VALUE) return NULL;
    DWORD t = GetFileSize(f, NULL), n = 0;
    if (t == INVALID_FILE_SIZE || t > 16u << 20) { CloseHandle(f); return NULL; }
    char *b = calloc(1, t + 2);
    if (!b || !ReadFile(f, b, t, &n, NULL)) { free(b); CloseHandle(f); return NULL; }
    CloseHandle(f);
    if (n >= 2 && (BYTE)b[0] == 0xFF && (BYTE)b[1] == 0xFE) {
        wchar_t *w = _wcsdup((wchar_t *)(b + 2)); free(b); return w;
    }
    int k = MultiByteToWideChar(CP_UTF8, 0, b, -1, NULL, 0);
    wchar_t *w = calloc(k + 1, sizeof(wchar_t));
    if (w) MultiByteToWideChar(CP_UTF8, 0, b, -1, w, k);
    free(b); return w;
}

static wchar_t *recortar(wchar_t *s) {
    while (*s == L' ' || *s == L'\t' || *s == L'"') s++;
    size_t l = wcslen(s);
    while (l && wcschr(L" \t\"\r", s[l - 1])) s[--l] = 0;
    return s;
}

static void agregarId(Inf *inf, const wchar_t *id) {
    if (!wcschr(id, L'\\') || wcslen(id) >= LARGO_ID) return;
    if (inf->n % 64 == 0) {
        void *p = realloc(inf->ids, (inf->n + 64) * sizeof *inf->ids);
        if (!p) return;
        inf->ids = p;
    }
    wcscpy(inf->ids[inf->n++], id);
}

// Toma los IDs de líneas "%nombre% = seccion, ID[, ID...]".
static int leerInf(const wchar_t *ruta, Inf *inf) {
    wchar_t *t = leerTexto(ruta), *l, *sig;
    if (!t) return 0;
    memset(inf, 0, sizeof *inf); wcsncpy(inf->ruta, ruta, MAX_PATH - 1);
    for (l = t; l; l = sig) {
        if ((sig = wcschr(l, L'\n'))) *sig++ = 0;
        wchar_t *c = wcschr(l, L';'), *ig;
        if (c) *c = 0;
        if (!(ig = wcschr(l, L'='))) continue;
        *ig++ = 0;
        if (!_wcsicmp(recortar(l), L"DriverVer")) {
            wchar_t *v = wcschr(ig, L','); if (v) wcsncpy(inf->ver, recortar(v + 1), 63);
            continue;
        }
        for (wchar_t *p = wcschr(ig, L','); p;) {
            wchar_t *q = wcschr(++p, L','); if (q) *q = 0;
            wchar_t *id = recortar(p);
            if (!_wcsnicmp(id, L"PCI\\", 4) || !_wcsnicmp(id, L"ACPI\\", 5)) agregarId(inf, id);
            p = q;
        }
    }
    free(t); return inf->n > 0;
}

static void buscarInfs(const wchar_t *dir, int nivel) {
    wchar_t p[MAX_PATH]; WIN32_FIND_DATAW d;
    if (_snwprintf(p, MAX_PATH, L"%ls\\*", dir) < 0) return;
    HANDLE h = FindFirstFileW(p, &d);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        if (d.cFileName[0] == L'.' || _snwprintf(p, MAX_PATH, L"%ls\\%ls", dir, d.cFileName) < 0) continue;
        size_t l = wcslen(d.cFileName);
        if (d.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) { if (nivel < 6) buscarInfs(p, nivel + 1); }
        else if (l > 4 && !_wcsicmp(d.cFileName + l - 4, L".inf") && nInfs < MAX_INF && leerInf(p, &infs[nInfs])) nInfs++;
    } while (FindNextFileW(h, &d));
    FindClose(h);
}

static int compararVersion(const wchar_t *a, const wchar_t *b) {
    for (int i = 0; i < 4; i++) {
        long x = wcstol(a, (wchar_t **)&a, 10), y = wcstol(b, (wchar_t **)&b, 10);
        if (x != y) return x < y ? -1 : 1;
        if (*a == L'.') a++;
        if (*b == L'.') b++;
    }
    return 0;
}

// Posición del ID más específico del equipo que aparece en el INF (0 = exacto), o -1.
static int calce(const Ctrl *c, const Inf *inf) {
    for (int i = 0; i < c->n; i++)
        for (int j = 0; j < inf->n; j++)
            if (!_wcsicmp(c->ids[i], inf->ids[j])) return i;
    return -1;
}

static void cargarBiblioteca(void) {
    for (int i = 0; i < nInfs; i++) free(infs[i].ids);
    nInfs = 0; free(incluidos.ids); memset(&incluidos, 0, sizeof incluidos);
    wchar_t p[MAX_PATH];
    if (raizUsb[0]) { _snwprintf(p, MAX_PATH, L"%ls\\ssdtector\\drivers", raizUsb); buscarInfs(p, 0); }
    _snwprintf(p, MAX_PATH, L"%ls\\incluidos.txt", dirExe);
    if (!existe(p)) _snwprintf(p, MAX_PATH, L"%ls\\ssdtector\\incluidos.txt", raizUsb);
    wchar_t *t = leerTexto(p), *l, *sig;
    if (!t) return;
    for (l = t; l; l = sig) { if ((sig = wcschr(l, L'\n'))) *sig++ = 0; agregarId(&incluidos, recortar(l)); }
    free(t);
}

// ---------- Hardware ----------

static void leerIds(HDEVINFO s, SP_DEVINFO_DATA *d, DWORD prop, Ctrl *c) {
    wchar_t b[8192] = {0};
    if (!SetupDiGetDeviceRegistryPropertyW(s, d, prop, NULL, (BYTE *)b, sizeof b - 4, NULL)) return;
    for (wchar_t *p = b; *p && c->n < MAX_IDS; p += wcslen(p) + 1)
        if (wcslen(p) < LARGO_ID) wcscpy(c->ids[c->n++], p);
}

// Clase PCI 01xx = almacenamiento; 0805 = lector SD / eMMC.
static int esAlmacenamiento(const Ctrl *c) {
    for (int i = 0; i < c->n; i++)
        if (wcsstr(c->ids[i], L"CC_01") || wcsstr(c->ids[i], L"CC_0805")) return 1;
    return 0;
}

static const wchar_t *familia(const Ctrl *c) {
    static const struct { const wchar_t *id, *nom; } f[] = {
        {L"VEN_8086&DEV_9A0B", L"Intel VMD / RST (11ª gen)"},
        {L"VEN_8086&DEV_467F", L"Intel VMD / RST (12ª a 14ª gen)"},
        {L"VEN_8086&DEV_A77F", L"Intel VMD / RST (13ª y 14ª gen)"},
        {L"VEN_8086&DEV_7D0B", L"Intel VMD / RST (Core Ultra serie 1 / Arrow Lake H-U)"},
        {L"VEN_8086&DEV_AD0B", L"Intel VMD / RST (Core Ultra 200S)"},
        {L"VEN_8086&DEV_B06F", L"Intel VMD / RST (Panther Lake)"},
        {L"VEN_1022&DEV_B000", L"AMD RAID (NVMe)"},
        {L"VEN_1AF4", L"VirtIO (máquina virtual)"},
    };
    for (size_t k = 0; k < sizeof f / sizeof *f; k++) if (c->n && wcsstr(c->ids[0], f[k].id)) return f[k].nom;
    int intel = c->n && wcsstr(c->ids[0], L"VEN_8086"), amd = c->n && wcsstr(c->ids[0], L"VEN_1022");
    for (int i = 0; i < c->n; i++) {
        if (wcsstr(c->ids[i], L"CC_0104")) return intel ? L"Intel RAID / RST / Optane" : amd ? L"AMD RAID" : L"Controlador RAID";
        if (wcsstr(c->ids[i], L"CC_0108")) return L"SSD NVMe directo";
        if (wcsstr(c->ids[i], L"CC_0106")) return L"SATA (AHCI)";
        if (wcsstr(c->ids[i], L"CC_0805")) return L"Lector SD / eMMC";
    }
    return L"Controlador de almacenamiento";
}

// En modo RAID, AMD presenta los NVMe como 1022:B000. El driver NVMe genérico
// calza por clase pero no entrega el disco: hace falta rcbottom.
static int esNvmeRaidAmd(const Ctrl *c) { return c->n && wcsstr(c->ids[0], L"VEN_1022&DEV_B000"); }

static void evaluar(Ctrl *c) {
    c->incluido = calce(c, &incluidos) >= 0 && !esNvmeRaidAmd(c);
    c->inf = -1; int mejor = 999;
    for (int i = 0; i < nInfs; i++) {
        int r = calce(c, &infs[i]);
        if (r < 0 || r > mejor) continue;
        if (r < mejor || compararVersion(infs[i].ver, infs[c->inf].ver) > 0) { mejor = r; c->inf = i; }
    }
}

static void leerControladores(void) {
    nCtrls = 0;
    HDEVINFO s = SetupDiGetClassDevsW(NULL, L"PCI", NULL, DIGCF_ALLCLASSES | DIGCF_PRESENT);
    SP_DEVINFO_DATA d; memset(&d, 0, sizeof d); d.cbSize = sizeof d;
    for (DWORD i = 0; s != INVALID_HANDLE_VALUE && SetupDiEnumDeviceInfo(s, i, &d) && nCtrls < MAX_CTRL; i++) {
        Ctrl *c = &ctrls[nCtrls]; memset(c, 0, sizeof *c);
        leerIds(s, &d, SPDRP_HARDWAREID, c); leerIds(s, &d, SPDRP_COMPATIBLEIDS, c);
        if (!esAlmacenamiento(c)) continue;
        if (!SetupDiGetDeviceRegistryPropertyW(s, &d, SPDRP_FRIENDLYNAME, NULL, (BYTE *)c->nombre, sizeof c->nombre - 2, NULL))
            SetupDiGetDeviceRegistryPropertyW(s, &d, SPDRP_DEVICEDESC, NULL, (BYTE *)c->nombre, sizeof c->nombre - 2, NULL);
        ULONG est = 0;
        if (CM_Get_DevNode_Status(&est, &c->problema, d.DevInst, 0) == CR_SUCCESS)
            c->funciona = (est & DN_STARTED) && !(est & DN_HAS_PROBLEM);
        wchar_t srv[64] = L"";
        SetupDiGetDeviceRegistryPropertyW(s, &d, SPDRP_SERVICE, NULL, (BYTE *)srv, sizeof srv - 2, NULL);
        if (esNvmeRaidAmd(c) && !_wcsicmp(srv, L"stornvme")) c->funciona = 0;
        nCtrls++;
    }
    if (s != INVALID_HANDLE_VALUE) SetupDiDestroyDeviceInfoList(s);
    if (simulado[0] && nCtrls < MAX_CTRL) {   // --simular: controlador ficticio para pruebas
        Ctrl *c = &ctrls[nCtrls++]; memset(c, 0, sizeof *c);
        wcscpy(c->nombre, L"(simulado)"); c->problema = CM_PROB_FAILED_INSTALL;
        wcscpy(c->ids[c->n++], simulado);
        wchar_t *cc = wcsstr(simulado, L"&CC_");
        if (cc) { wcscpy(c->ids[c->n], simulado); c->ids[c->n++][cc - simulado] = 0;
                  _snwprintf(c->ids[c->n++], LARGO_ID, L"PCI\\%ls", cc + 1); }
    }
    for (int i = 0; i < nCtrls; i++) evaluar(&ctrls[i]);
}

static void leerDiscos(void) {
    nDiscos = 0;
    for (int i = 0; i < 64 && nDiscos < MAX_DISCOS; i++) {
        wchar_t p[64]; _snwprintf(p, 64, L"\\\\.\\PhysicalDrive%d", i);
        HANDLE h = CreateFileW(p, 0, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
        if (h == INVALID_HANDLE_VALUE) continue;
        Disco *d = &discos[nDiscos++]; memset(d, 0, sizeof *d);
        BYTE b[2048] = {0}; DWORD n;
        STORAGE_PROPERTY_QUERY q = { StorageDeviceProperty, PropertyStandardQuery, {0} };
        if (DeviceIoControl(h, IOCTL_STORAGE_QUERY_PROPERTY, &q, sizeof q, b, sizeof b - 1, &n, NULL)) {
            STORAGE_DEVICE_DESCRIPTOR *s = (void *)b; d->bus = s->BusType;
            char m[200] = "";
            if (s->VendorIdOffset && s->VendorIdOffset < sizeof b) _snprintf(m, 99, "%.60s ", (char *)b + s->VendorIdOffset);
            if (s->ProductIdOffset && s->ProductIdOffset < sizeof b) strncat(m, (char *)b + s->ProductIdOffset, 90);
            wchar_t w[200] = L""; MultiByteToWideChar(CP_ACP, 0, m, -1, w, 199); wcscpy(d->modelo, recortar(w));
        }
        BYTE g[512];
        if (DeviceIoControl(h, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, NULL, 0, g, sizeof g, &n, NULL))
            d->bytes = ((DISK_GEOMETRY_EX *)g)->DiskSize.QuadPart;
        CloseHandle(h);
    }
}

static int esExterno(const Disco *d) { return d->bus == BusTypeUsb || d->bus == BusType1394 || d->bus == BusTypeVirtual || d->bus == BusTypeFileBackedVirtual; }

static int discosInternos(int soloBuenos) {
    int n = 0;
    for (int i = 0; i < nDiscos; i++) if (!esExterno(&discos[i]) && (!soloBuenos || discos[i].bytes)) n++;
    return n;
}

static const wchar_t *nombreBus(int b) {
    switch (b) {
        case BusTypeUsb: return L"USB"; case BusTypeNvme: return L"NVMe"; case BusTypeSata: return L"SATA";
        case BusTypeAta: return L"ATA"; case BusTypeRAID: return L"RAID/VMD"; case BusTypeSd: return L"SD";
        case BusTypeMmc: return L"eMMC"; case BusTypeScsi: return L"SCSI"; case BusTypeSas: return L"SAS";
        case BusTypeUfs: return L"UFS"; default: return L"otro";
    }
}

// ---------- Pendrive y carga de drivers ----------

static int buscarPendrive(void) {
    wchar_t p[MAX_PATH];
    // Ejecutado desde el propio pendrive (raíz o carpeta ssdtector)
    _snwprintf(p, MAX_PATH, L"%ls\\ssdtector\\drivers", dirExe);
    if (existe(p)) { wcscpy(raizUsb, dirExe); return 1; }
    for (wchar_t l = L'C'; l <= L'Z'; l++) {
        if (enPE && l == L'X') continue;
        _snwprintf(p, MAX_PATH, L"%lc:\\ssdtector\\drivers", l);
        if (existe(p)) { _snwprintf(raizUsb, MAX_PATH, L"%lc:", l); return 1; }
    }
    return 0;
}

static int operarCarpeta(UINT op, const wchar_t *de, const wchar_t *a) {
    wchar_t x[MAX_PATH + 1] = {0}, y[MAX_PATH + 1] = {0};   // doble terminador
    wcsncpy(x, de, MAX_PATH - 1); if (a) wcsncpy(y, a, MAX_PATH - 1);
    SHFILEOPSTRUCTW s = { 0 };
    s.wFunc = op; s.pFrom = x; s.pTo = a ? y : NULL;
    s.fFlags = FOF_NO_UI;
    return SHFileOperationW(&s) == 0 && !s.fAnyOperationsAborted;
}

// Quita lo que quedó de otro computador: Setup instalaría todo lo que haya ahí.
static void limpiarAnteriores(void) {
    wchar_t p[MAX_PATH]; WIN32_FIND_DATAW d;
    if (!raizUsb[0]) return;
    _snwprintf(p, MAX_PATH, L"%ls\\$WinPEDriver$\\ssdtector_*", raizUsb);
    HANDLE h = FindFirstFileW(p, &d);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        _snwprintf(p, MAX_PATH, L"%ls\\$WinPEDriver$\\%ls", raizUsb, d.cFileName);
        operarCarpeta(FO_DELETE, p, NULL);
    } while (FindNextFileW(h, &d));
    FindClose(h);
}

static DWORD ejecutar(wchar_t *cmd, int visible) {
    STARTUPINFOW si; PROCESS_INFORMATION pi; DWORD r = 1;
    memset(&si, 0, sizeof si); si.cb = sizeof si;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, visible ? CREATE_NEW_CONSOLE : CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) return GetLastError();
    WaitForSingleObject(pi.hProcess, visible ? INFINITE : 120000);
    GetExitCodeProcess(pi.hProcess, &r); CloseHandle(pi.hProcess); CloseHandle(pi.hThread);
    return r;
}

// Deja el driver en $WinPEDriver$: Setup lo carga al abrirse y lo instala en el
// Windows nuevo. NO usar drvload antes (probado con 26100.10251):
//  - drvload + $WinPEDriver$: Setup aborta con 0x80070103.
//  - drvload solo: instala, pero el Windows nuevo no arranca (0x7B).
static int prepararDriver(const Inf *inf) {
    wchar_t dir[MAX_PATH], dest[MAX_PATH], p[MAX_PATH];
    wcscpy(dir, inf->ruta); wchar_t *arch = wcsrchr(dir, L'\\'); *arch++ = 0;
    wchar_t *nom = wcsrchr(dir, L'\\'); nom = nom ? nom + 1 : dir;
    _snwprintf(dest, MAX_PATH, L"%ls\\$WinPEDriver$", raizUsb); CreateDirectoryW(dest, NULL);
    _snwprintf(dest, MAX_PATH, L"%ls\\$WinPEDriver$\\ssdtector_%ls", raizUsb, nom);
    if (existe(dest)) operarCarpeta(FO_DELETE, dest, NULL);
    di(GRIS, L"   Preparando %ls %ls... ", arch, inf->ver);
    _snwprintf(p, MAX_PATH, L"%ls\\%ls", dest, arch);
    if (!operarCarpeta(FO_COPY, dir, dest) || !existe(p)) {
        operarCarpeta(FO_DELETE, dest, NULL);   // una copia a medias haría fallar a Setup
        di(ROJO, L"no se pudo copiar al pendrive\n"); return 0;
    }
    di(VERDE, L"listo\n"); return 1;
}

static void prepararFaltantes(void) {
    int hecho[MAX_INF] = {0};   // 1 = copiado, 2 = falló
    for (int i = 0; i < nCtrls; i++) {
        Ctrl *c = &ctrls[i];
        if (c->funciona || c->inf < 0) continue;
        if (!hecho[c->inf]) hecho[c->inf] = prepararDriver(&infs[c->inf]) ? 1 : 2;
        c->preparado = hecho[c->inf] == 1;
    }
}

// ---------- Informe ----------

static void leerBios(const wchar_t *v, wchar_t *o, DWORD t) {
    o[0] = 0;
    RegGetValueW(HKEY_LOCAL_MACHINE, L"HARDWARE\\DESCRIPTION\\System\\BIOS", v, RRF_RT_REG_SZ, NULL, o, &t);
}

static void guardarInforme(void) {
    wchar_t mod[128], p[MAX_PATH]; SYSTEMTIME t; DWORD n;
    if (!raizUsb[0] || !informe) return;
    leerBios(L"SystemProductName", mod, sizeof mod);
    for (wchar_t *c = mod; *c; c++) if (!iswalnum(*c)) *c = L'_';
    GetLocalTime(&t);
    _snwprintf(p, MAX_PATH, L"%ls\\ssdtector\\informes", raizUsb); CreateDirectoryW(p, NULL);
    _snwprintf(p, MAX_PATH, L"%ls\\ssdtector\\informes\\%04d%02d%02d_%02d%02d%02d_%.60ls.txt", raizUsb,
               t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond, mod);
    HANDLE h = CreateFileW(p, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) { di(AMARILLO, L"\n(No se pudo guardar el informe en el pendrive.)\n"); return; }
    int k = WideCharToMultiByte(CP_UTF8, 0, informe, -1, NULL, 0, NULL, NULL); char *u = malloc(k);
    if (u) {
        WideCharToMultiByte(CP_UTF8, 0, informe, -1, u, k, NULL, NULL);
        WriteFile(h, "\xEF\xBB\xBF", 3, &n, NULL); WriteFile(h, u, k - 1, &n, NULL); free(u);
    }
    FlushFileBuffers(h); CloseHandle(h);
    di(GRIS, L"\nInforme guardado en %ls\n", p);
}

// ID corto para buscar: PCI\VEN_xxxx&DEV_xxxx (con la clase si es modo RAID).
static void idBusqueda(const Ctrl *c, wchar_t *o) {
    wcsncpy(o, c->n ? c->ids[0] : L"?", LARGO_ID - 1); o[LARGO_ID - 1] = 0;
    wchar_t *a = wcschr(o, L'&'); if (a && (a = wcschr(a + 1, L'&'))) *a = 0;
}

// Devuelve 0 = todo bien, 1 = falta un driver, 2 = no es problema de driver.
static int revisar(void) {
    wchar_t fab[128], mod[128];
    leerControladores(); leerDiscos();
    if (enPE && modoSetup && raizUsb[0]) {
        int falta = 0;
        for (int i = 0; i < nCtrls; i++) falta |= !ctrls[i].funciona && ctrls[i].inf >= 0;
        if (falta) { di(AMARILLO, L"\n Falta un driver y está en el pendrive:\n"); prepararFaltantes(); }
    }
    leerBios(L"SystemManufacturer", fab, sizeof fab); leerBios(L"SystemProductName", mod, sizeof mod);
    di(CELESTE, L"\n SSDTECTOR"); di(GRIS, L"  %ls %ls  [%ls]\n", fab, mod, enPE ? L"instalador" : L"Windows");

    di(BLANCO, L"\n CONTROLADORES DE DISCO\n");
    int faltan = 0, sinDriver = 0, preparados = 0;
    for (int i = 0; i < nCtrls; i++) {
        Ctrl *c = &ctrls[i];
        // Dentro del instalador manda el estado real; en Windows, si el instalador trae el driver.
        int ok = enPE ? c->funciona : (incluidos.n ? c->incluido : c->funciona);
        if (ok) di(VERDE, L"  [ OK ] "); else if (c->inf >= 0) di(AMARILLO, L"  [ !! ] "); else di(ROJO, L"  [FALTA] ");
        di(BLANCO, L"%ls", familia(c)); di(GRIS, L"  %ls\n         %ls\n", c->nombre, c->n ? c->ids[0] : L"");
        if (ok) continue;
        if (c->preparado) {
            preparados++;
            di(VERDE, L"         Driver preparado: el instalador lo cargará solo al abrirse.\n");
            di(GRIS, L"         %ls (%ls)\n", infs[c->inf].ruta, infs[c->inf].ver);
            continue;
        }
        faltan++;
        wchar_t id[LARGO_ID]; idBusqueda(c, id);
        if (c->inf >= 0) {
            di(AMARILLO, enPE ? L"         El driver está en el pendrive (problema %lu). Elige esta carpeta en \"Cargar controlador\":\n"
                              : L"         Windows no lo trae; el pendrive lo cargará solo al instalar.\n", c->problema);
            di(GRIS, L"         %ls (%ls)\n", infs[c->inf].ruta, infs[c->inf].ver);
        } else {
            sinDriver++;
            di(ROJO, L"         Hay que descargar el driver. En otro PC abre \"ssdtector.cmd\" y elige\n         \"Buscar drivers pendientes\", o busca este ID en catalog.update.microsoft.com:\n");
            di(BLANCO, L"         ID_FALTANTE: %ls\n", id);
        }
    }
    if (!nCtrls) di(ROJO, L"  No se detectó ninguno.\n");
    if (!enPE && !incluidos.n) di(AMARILLO, L"  Aviso: falta incluidos.txt; se muestra solo el estado en este Windows.\n");

    di(BLANCO, L"\n DISCOS VISIBLES AHORA\n");
    int ceros = 0;
    for (int i = 0; i < nDiscos; i++) {
        Disco *d = &discos[i];
        if (!d->bytes) { ceros += !esExterno(d); di(ROJO, L"  [0 bytes] "); }
        else di(esExterno(d) ? GRIS : VERDE, L"  %7.1f GB ", d->bytes / 1e9);
        di(GRIS, L"%ls (%ls)%ls\n", d->modelo, nombreBus(d->bus), esExterno(d) ? L"  <- externo" : L"");
    }
    if (!nDiscos) di(ROJO, L"  Ninguno.\n");

    di(BLANCO, L"\n RESULTADO\n");
    int r = 0;
    if (sinDriver) { r = 1; di(ROJO, L"  Falta un driver que NO está en el pendrive (ver ID_FALTANTE arriba).\n"); }
    else if (faltan && enPE) { r = 1; di(ROJO, L"  Carga el driver a mano en el instalador con \"Cargar controlador\".\n  Alternativa: desactivar VMD/RAID en la BIOS\n  (solo si vas a borrar el disco: el Windows actual puede dejar de arrancar).\n"); }
    else if (faltan) di(AMARILLO, L"  Este equipo necesita un driver extra y tu pendrive ya lo tiene.\n");
    if (ceros) { r = r ? r : 2; di(ROJO, L"  Hay un disco que responde con 0 bytes: no es falta de driver. Puede ser falla\n  del disco o incompatibilidad del adaptador; pruébalo directo en la ranura M.2.\n"); }
    if (preparados && !faltan) di(VERDE, L"  Faltaba un driver y ya quedó preparado: el disco aparecerá en el instalador.\n");
    if (!discosInternos(1) && !faltan && !preparados && !ceros) {
        r = 2;
        di(ROJO, L"  Los controladores funcionan, pero no aparece ningún disco interno.\n  No es un problema de driver: revisa que el SSD esté bien puesto, que la BIOS\n  lo vea y que la ranura sea compatible (NVMe o SATA).\n");
    }
    if (!r && discosInternos(1) && !faltan && !preparados) di(VERDE, L"  El instalador puede ver el disco. No necesitas drivers extra.\n");
    if (!raizUsb[0]) di(AMARILLO, L"  Aviso: no encontré la carpeta ssdtector\\drivers del pendrive.\n");
    return r;
}

// ---------- Teclado ----------

static int tecla(int seg) {   // 0 si se acaba el tiempo; seg < 0 espera siempre
    HANDLE h = GetStdHandle(STD_INPUT_HANDLE); INPUT_RECORD r; DWORD n, m;
    if (!GetConsoleMode(h, &m)) return 0;
    FlushConsoleInputBuffer(h);
    ULONGLONG fin = GetTickCount64() + (seg < 0 ? 0 : seg * 1000ULL);
    for (;;) {
        ULONGLONG a = GetTickCount64();
        if (seg >= 0 && a >= fin) return 0;
        if (WaitForSingleObject(h, seg < 0 ? INFINITE : (DWORD)(fin - a)) != WAIT_OBJECT_0) return 0;
        if (!ReadConsoleInputW(h, &r, 1, &n)) return 0;
        if (r.EventType == KEY_EVENT && r.Event.KeyEvent.bKeyDown && r.Event.KeyEvent.wVirtualKeyCode)
            return r.Event.KeyEvent.wVirtualKeyCode;
    }
}

int wmain(int argc, wchar_t **argv) {
    for (int i = 1; i < argc; i++) {
        if (!wcscmp(argv[i], L"--setup")) modoSetup = 1;
        else if (!wcscmp(argv[i], L"--sin-pausa")) sinPausa = 1;
        else if (!wcscmp(argv[i], L"--simular") && i + 1 < argc) wcsncpy(simulado, argv[++i], LARGO_ID - 1);
        else { di(GRIS, L"Uso: ssdtector.exe [--sin-pausa] [--simular \"PCI\\VEN_8086&DEV_467F&CC_0104\"]\n"); return 64; }
    }
    HKEY k; enPE = RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SYSTEM\\CurrentControlSet\\Control\\MiniNT", 0, KEY_READ, &k) == ERROR_SUCCESS;
    if (enPE) RegCloseKey(k);
    GetModuleFileNameW(NULL, dirExe, MAX_PATH);
    wchar_t *b = wcsrchr(dirExe, L'\\'); if (b) *b = 0;
    SetConsoleTitleW(L"ssdtector");
    if (modoSetup) di(GRIS, L"\n Revisando si el instalador puede ver el disco...\n");
    for (int s = 0; !buscarPendrive() && enPE && s < 15; s++) Sleep(1000);
    if (enPE && modoSetup) limpiarAnteriores();   // nunca con Setup ya abierto

    for (;;) {
        free(informe); informe = NULL; largoInforme = 0;
        cargarBiblioteca();
        int r = revisar();
        if (!simulado[0]) guardarInforme();
        if (sinPausa) return r;
        int t;
        if (modoSetup && !r) {
            di(GRIS, L"\n Sigo con la instalación en 20 segundos ([Enter] = seguir ya, otra tecla = quedarse aquí)... ");
            if (!(t = tecla(20)) || t == VK_RETURN) return 0;
            di(GRIS, L"\n");
        }
        di(BLANCO, modoSetup ? L"\n [Enter] seguir con la instalación   [R] revisar de nuevo   [C] consola " : L"\n [Enter] salir   [R] revisar de nuevo ");
        do t = tecla(-1); while (t && t != VK_RETURN && t != 'R' && !(modoSetup && t == 'C'));
        di(GRIS, L"\n");
        if (t == 'C') { wchar_t c[] = L"cmd.exe"; ejecutar(c, 1); }
        else if (t != 'R') return r;
        if (!raizUsb[0]) buscarPendrive();
    }
}
