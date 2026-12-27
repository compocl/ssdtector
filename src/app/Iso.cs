// Encuentra los ISO de Windows 10 y 11 de los discos. Los lee por dentro (UDF y WIM), sin montarlos.
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Threading;
using System.Xml;

class IsoWindows
{
    public string Ruta, Idioma;
    public long Bytes;
    public int Comcolacion;     // 0: no se reconoció
    public override string ToString()
    {
        if (Comcolacion == 0) return Ruta;
        return "Windows " + (Comcolacion >= 22000 ? "11" : "10") + " (" + Comcolacion + (Idioma == "" ? "" : ", " + Idioma) + ")  -  " + Ruta;
    }

    // Devuelve null si no es un instalador de Windows 10 u 11 de 64 bits.
    public static IsoWindows Leer(string ruta)
    {
        try
        {
            using (var f = new FileStream(ruta, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                var u = new Udf(f); var fuentes = u.Buscar(u.Raiz, "sources");
                if (fuentes == null) return null;
                foreach (var n in new[] { "install.wim", "install.esd" })
                {
                    var a = u.Buscar(fuentes, n); if (a == null) continue;
                    var c = u.Leer(a, 0, 208);
                    if (Encoding.ASCII.GetString(c, 0, 5) != "MSWIM") return null;
                    long largo = BitConverter.ToInt64(c, 72) & 0xFFFFFFFFFFFFFF, pos = BitConverter.ToInt64(c, 80);
                    if (largo < 2 || largo > 16 << 20) return null;
                    var o = new XmlReaderSettings(); o.DtdProcessing = DtdProcessing.Prohibit; o.XmlResolver = null;
                    var x = new XmlDocument(); x.XmlResolver = null;
                    using (var r = XmlReader.Create(new StringReader(Encoding.Unicode.GetString(u.Leer(a, pos, (int)largo)).TrimStart('\uFEFF')), o)) x.Load(r);
                    var w = x.SelectSingleNode("//IMAGE/WINDOWS[ARCH='9' and INSTALLATIONTYPE='Client' and VERSION/MAJOR='10']");
                    if (w == null) return null;
                    var b = w.SelectSingleNode("VERSION/BUILD"); var i = w.SelectSingleNode("LANGUAGES/DEFAULT") ?? w.SelectSingleNode("LANGUAGES/LANGUAGE");
                    return new IsoWindows { Ruta = ruta, Bytes = f.Length, Comcolacion = int.Parse(b.InnerText), Idioma = i == null ? "" : i.InnerText };
                }
            }
        }
        catch (Exception) { }   // dañado, incompleto, en uso o de otro formato
        return null;
    }

    // Recorre todos los discos a la vez; primero las carpetas donde suelen quedar las descargas.
    public static void BuscarTodos(Func<bool> parar, Action<IsoWindows> hallado)
    {
        string perfil = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var hilos = new List<Thread>();
        foreach (var d in DriveInfo.GetDrives())
        {
            var inicio = new List<string>();
            try
            {
                if (!d.IsReady || (d.DriveType != DriveType.Fixed && d.DriveType != DriveType.Removable)) continue;
                string raiz = d.RootDirectory.FullName;
                if (perfil.StartsWith(raiz, StringComparison.OrdinalIgnoreCase)) foreach (var n in new[] { "Downloads", "Desktop", "Documents" }) inicio.Add(Path.Combine(perfil, n));
                inicio.Add(raiz);
            }
            catch (Exception) { continue; }
            var h = new Thread((ThreadStart)delegate { Recorrer(inicio, parar, hallado); }); h.IsBackground = true; h.Start(); hilos.Add(h);
        }
        foreach (var h in hilos) h.Join();
    }

    // Por niveles: lo que está cerca de la raíz aparece primero.
    public static void Recorrer(List<string> inicio, Func<bool> parar, Action<IsoWindows> hallado)
    {
        var vistas = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var cola = new Queue<string>(inicio);
        string windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        while (cola.Count > 0 && !parar())
        {
            string dir = cola.Dequeue(); if (!vistas.Add(dir)) continue;
            try
            {
                foreach (var e in new DirectoryInfo(dir).EnumerateFileSystemInfos())
                {
                    if (parar()) return;
                    // Ni enlaces (evita vueltas) ni archivos que están solo en la nube (abrirlos los descargaría).
                    if ((e.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Offline | (FileAttributes)0x440000)) != 0) continue;
                    var f = e as FileInfo;
                    if (f == null)
                    {
                        if (e.Name != "$Recycle.Bin" && e.Name != "System Volume Information" && !e.FullName.Equals(windows, StringComparison.OrdinalIgnoreCase)) cola.Enqueue(e.FullName);
                    }
                    else if (f.Extension.Equals(".iso", StringComparison.OrdinalIgnoreCase) && f.Length > 1L << 30)
                    {
                        var i = Leer(f.FullName); if (i != null) hallado(i);
                    }
                }
            }
            catch (Exception) { }   // carpeta sin acceso o ruta demasiado larga
        }
    }
}

// Lo justo de UDF 1.02, el formato de los ISO de Windows. El contenido no es de confianza: todo largo se limita.
class Udf
{
    const int S = 2048;
    public class Archivo { public long Largo; public byte[] Dentro; public List<long[]> Tramos = new List<long[]>(); }
    readonly Stream f; readonly long particion;
    public readonly Archivo Raiz;

    public Udf(Stream f)
    {
        this.f = f;
        var a = Sector(256); if (Tag(a) != 2) throw new InvalidDataException();
        long inicio = U32(a, 20), cuantos = Math.Min(U32(a, 16) / S, 64), conjunto = -1;
        for (long i = 0; i < cuantos; i++)
        {
            var d = Sector(inicio + i); int t = Tag(d);
            if (t == 5) particion = U32(d, 188);
            else if (t == 6) { if (U32(d, 212) != S) throw new InvalidDataException(); conjunto = U32(d, 252); }
            else if (t == 8) break;
        }
        if (conjunto < 0) throw new InvalidDataException();
        var c = Sector(particion + conjunto); if (Tag(c) != 256) throw new InvalidDataException();
        Raiz = Abrir(U32(c, 404));
    }

    static int Tag(byte[] b) { return BitConverter.ToUInt16(b, 0); }
    static long U32(byte[] b, int i) { return BitConverter.ToUInt32(b, i); }
    byte[] Sector(long n) { var b = new byte[S]; Llenar(n * S, b, 0, S); return b; }

    void Llenar(long pos, byte[] b, int i, int n)
    {
        f.Position = pos;
        while (n > 0) { int k = f.Read(b, i, n); if (k <= 0) throw new EndOfStreamException(); i += k; n -= k; }
    }

    Archivo Abrir(long bloque)
    {
        var b = Sector(particion + bloque); int t = Tag(b), p = t == 261 ? 168 : t == 266 ? 208 : -1;
        if (p < 0) throw new InvalidDataException();
        var a = new Archivo(); a.Largo = BitConverter.ToInt64(b, 56);
        int i = checked(p + 8 + (int)U32(b, p)), fin = checked(i + (int)U32(b, p + 4)), tipo = b[34] & 7, paso = tipo == 0 ? 8 : 16;
        if (fin > S) throw new InvalidDataException();
        if (tipo == 3) { a.Dentro = new byte[fin - i]; Array.Copy(b, i, a.Dentro, 0, fin - i); return a; }
        if (tipo > 1) throw new InvalidDataException();
        for (; i + paso <= fin; i += paso)
        {
            long n = U32(b, i) & 0x3FFFFFFF; if (n == 0) break;
            a.Tramos.Add(new[] { (particion + U32(b, i + 4)) * S, n });
        }
        return a;
    }

    public byte[] Leer(Archivo a, long pos, int n)
    {
        if (pos < 0 || pos + n > a.Largo) throw new InvalidDataException();
        var r = new byte[n]; int i = 0;
        if (a.Dentro != null) { Array.Copy(a.Dentro, pos, r, 0, n); return r; }
        foreach (var t in a.Tramos)
        {
            if (pos >= t[1]) { pos -= t[1]; continue; }
            int k = (int)Math.Min(n - i, t[1] - pos); Llenar(t[0] + pos, r, i, k); i += k; pos = 0;
            if (i == n) return r;
        }
        throw new EndOfStreamException();
    }

    public Archivo Buscar(Archivo dir, string nombre)
    {
        if (dir.Largo > 4 << 20) throw new InvalidDataException();
        var b = Leer(dir, 0, (int)dir.Largo);
        for (int i = 0; i + 38 <= b.Length; )
        {
            if (BitConverter.ToUInt16(b, i) != 257) break;
            int largo = b[i + 19], uso = BitConverter.ToUInt16(b, i + 36), p = i + 38 + uso;
            if (p + largo > b.Length) break;
            if (largo > 1)
            {
                string s = b[p] == 16 ? Encoding.BigEndianUnicode.GetString(b, p + 1, largo - 1) : Encoding.GetEncoding(28591).GetString(b, p + 1, largo - 1);
                if (s.Equals(nombre, StringComparison.OrdinalIgnoreCase)) return Abrir(U32(b, i + 24));
            }
            i += (38 + uso + largo + 3) & ~3;
        }
        return null;
    }
}
