// Ventana de ssdtector: reúne las opciones y ejecuta el motor (ssdtector.ps1).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

[assembly: AssemblyTitle("ssdtector")]
[assembly: AssemblyProduct("ssdtector")]
[assembly: AssemblyDescription("Crea pendrives de Windows 10 y 11 que revisan el SSD y traen sus drivers")]
[assembly: AssemblyVersion("1.1.1.0")]
[assembly: AssemblyFileVersion("1.1.1.0")]

class Usb
{
    public int Numero { get; set; }
    public string Serie { get; set; }
    public string Nombre { get; set; }
    public long Bytes { get; set; }
    public int Extraible { get; set; }
    public string Letras { get; set; }
    public string Instalador { get; set; }
    public override string ToString()
    {
        return Nombre + "  -  " + (Bytes / 1e9).ToString("N0") + " GB" + (string.IsNullOrEmpty(Letras) ? "" : "  (" + Letras + ")");
    }
}

class Idioma
{
    public string Codigo, Nombre;
    public Idioma(string c, string n) { Codigo = c; Nombre = n; }
    public override string ToString() { return Nombre; }
}

class Ventana : Form
{
    static readonly string[] Idiomas = {
        "es-mx|Español (Latinoamérica)", "es-es|Español (España)", "en-us|Inglés (Estados Unidos)", "en-gb|Inglés (internacional)",
        "pt-br|Portugués (Brasil)", "pt-pt|Portugués (Portugal)", "fr-fr|Francés", "fr-ca|Francés (Canadá)", "de-de|Alemán", "it-it|Italiano",
        "ar-sa|Árabe", "bg-bg|Búlgaro", "cs-cz|Checo", "da-dk|Danés", "el-gr|Griego", "et-ee|Estonio", "fi-fi|Finés", "he-il|Hebreo",
        "hr-hr|Croata", "hu-hu|Húngaro", "ja-jp|Japonés", "ko-kr|Coreano", "lt-lt|Lituano", "lv-lv|Letón", "nb-no|Noruego", "nl-nl|Neerlandés",
        "pl-pl|Polaco", "ro-ro|Rumano", "ru-ru|Ruso", "sk-sk|Eslovaco", "sl-si|Esloveno", "sr-latn-rs|Serbio (latino)", "sv-se|Sueco",
        "th-th|Tailandés", "tr-tr|Turco", "uk-ua|Ucraniano", "zh-cn|Chino (simplificado)", "zh-tw|Chino (tradicional)" };

    readonly string dir, trabajo;
    readonly RadioButton w11 = new RadioButton(), w10 = new RadioButton(), iso = new RadioButton(), existente = new RadioButton();
    readonly ComboBox idioma = new ComboBox(), usb = new ComboBox(), isos = new ComboBox();
    readonly TextBox detalle = new TextBox();
    readonly Button elegir = new Button(), refrescar = new Button(), crear = new Button(), pendientes = new Button(), informes = new Button(), revisar = new Button();
    readonly CheckBox externos = new CheckBox(), conservar = new CheckBox();
    readonly ProgressBar barra = new ProgressBar();
    readonly Label estado = new Label(), nota = new Label(), busqueda = new Label();
    readonly List<Control> opciones = new List<Control>();
    List<Usb> discos = new List<Usb>();
    Process proceso; bool cancelado, buscado, buscando, manual; volatile bool cerrando, corto; volatile string montado;

    public Ventana(string dir, string trabajo)
    {
        this.dir = dir; this.trabajo = trabajo;
        Text = "ssdtector - pendrive de Windows con drivers de SSD";
        Font = new Font("Segoe UI", 9.75f); AutoScaleDimensions = new SizeF(96, 96); AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(620, 610); FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen; BackColor = Color.White;

        Titulo("1. ¿Qué Windows quieres?", 16);
        Poner(w11, "Windows 11 (se descarga de Microsoft)", 28, 44, 280); Poner(w10, "Windows 10 (se descarga de Microsoft)", 316, 44, 290);
        Poner(iso, "Usar un archivo ISO", 28, 72, 280); Poner(existente, "Ya tengo el pendrive de instalación", 316, 72, 290);
        var li = new Label(); Poner(li, "Idioma", 28, 108, 60); li.TextAlign = ContentAlignment.MiddleLeft;
        idioma.DropDownStyle = ComboBoxStyle.DropDownList; Poner(idioma, null, 92, 106, 240);
        foreach (var x in Idiomas) { var p = x.Split('|'); idioma.Items.Add(new Idioma(p[0], p[1])); }
        idioma.SelectedIndex = 0;
        isos.DropDownStyle = ComboBoxStyle.DropDownList; isos.DropDownWidth = 564; Poner(isos, null, 28, 106, 450); Poner(elegir, "Elegir...", 488, 104, 104);
        Poner(busqueda, "", 28, 140, 564); busqueda.AutoEllipsis = true;
        Poner(conservar, "Guardar la descarga para hacer más pendrives", 28, 138, 420);

        Titulo("2. Elige el pendrive", 178);
        usb.DropDownStyle = ComboBoxStyle.DropDownList; Poner(usb, null, 28, 208, 450); Poner(refrescar, "Actualizar", 488, 206, 104);
        Poner(externos, "Mostrar también discos duros y SSD externos", 28, 240, 420);
        nota.ForeColor = Color.FromArgb(176, 32, 32); Poner(nota, "", 28, 268, 564);

        crear.Font = new Font(Font, FontStyle.Bold); crear.BackColor = Color.FromArgb(0, 95, 184); crear.ForeColor = Color.White; crear.FlatStyle = FlatStyle.Flat;
        Poner(crear, "Crear pendrive", 28, 300, 564); crear.Height = 42;
        Poner(barra, null, 28, 354, 564); barra.Height = 14; Poner(estado, "", 28, 374, 564); estado.AutoEllipsis = true;
        detalle.Multiline = true; detalle.ReadOnly = true; detalle.ScrollBars = ScrollBars.Vertical; detalle.BackColor = Color.FromArgb(246, 246, 246);
        detalle.Font = new Font("Consolas", 9f); Poner(detalle, null, 28, 402, 564); detalle.Height = 140;

        Poner(pendientes, "Buscar drivers pendientes", 28, 558, 200); Poner(informes, "Ver informes", 238, 558, 150); Poner(revisar, "Revisar este PC", 398, 558, 194);
        pendientes.AccessibleDescription = "Descarga al pendrive los drivers que el detector marcó como faltantes";

        opciones.AddRange(new Control[] { w11, w10, iso, existente, idioma, isos, elegir, conservar, usb, refrescar, externos, pendientes, informes, revisar });
        foreach (var r in new[] { w11, w10, iso, existente }) r.CheckedChanged += delegate { Ajustar(); };
        w11.Checked = true;
        iso.CheckedChanged += delegate { if (iso.Checked) BuscarIso(); };
        isos.SelectedIndexChanged += delegate { Ajustar(); };
        isos.SelectionChangeCommitted += delegate { manual = true; };
        FormClosed += delegate { cerrando = true; };
        elegir.Click += delegate { ElegirIso(); };
        refrescar.Click += delegate { Listar(); };
        externos.CheckedChanged += delegate { Llenar(); };
        usb.SelectedIndexChanged += delegate { Ajustar(); };
        crear.Click += delegate { if (proceso != null) Cancelar(); else Crear(); };
        pendientes.Click += delegate { Motor("-Accion Pendientes", "Buscando drivers pendientes", null); };
        informes.Click += delegate { VerInformes(); };
        revisar.Click += delegate { Iniciar(Path.Combine(dir, "ssdtector.exe"), "--sin-pausa", "Revisando este PC", null); };
        Shown += delegate { Listar(); };
        FormClosing += AlCerrar;
    }

    void Poner(Control c, string texto, int x, int y, int ancho)
    {
        if (texto != null) c.Text = texto;
        c.SetBounds(x, y, ancho, c is Button ? 30 : 26); Controls.Add(c);
    }

    void Titulo(string t, int y)
    {
        var l = new Label(); l.Font = new Font("Segoe UI Semibold", 11.5f); Poner(l, t, 24, y, 560);
    }

    Usb Elegido { get { return usb.SelectedItem as Usb; } }

    void Ajustar()
    {
        bool baja = w11.Checked || w10.Checked;
        foreach (Control c in Controls) if (c is Label && c.Text == "Idioma") c.Visible = baja;
        idioma.Visible = conservar.Visible = baja; isos.Visible = elegir.Visible = busqueda.Visible = iso.Checked;
        crear.Text = proceso != null ? "Cancelar" : existente.Checked ? "Agregar detector y drivers" : "Crear pendrive";
        var u = Elegido;
        if (u == null) nota.Text = "Conecta un pendrive (16 GB para Windows 11, 8 GB para Windows 10) y presiona Actualizar.";
        else if (existente.Checked) nota.Text = string.IsNullOrEmpty(u.Instalador) ? "Ese pendrive no tiene un instalador de Windows." : "No se borra nada del pendrive.";
        else nota.Text = "Se borrará TODO lo que haya en " + u.Nombre + ".";
        crear.Enabled = proceso != null || (u != null && (existente.Checked ? !string.IsNullOrEmpty(u.Instalador) : !iso.Checked || isos.SelectedItem != null));
        foreach (var c in opciones) c.Enabled = proceso == null;
        crear.BackColor = crear.Enabled ? Color.FromArgb(0, 95, 184) : Color.FromArgb(214, 214, 214);
    }

    void ElegirIso()
    {
        using (var d = new OpenFileDialog())
        {
            d.Filter = "Imagen ISO (*.iso)|*.iso"; d.Title = "Elige el ISO de Windows 10 u 11";
            if (d.ShowDialog(this) != DialogResult.OK) return;
            manual = true;
            // Si no se reconoce se acepta igual: el motor lo revisa antes de borrar nada.
            isos.SelectedIndex = Agregar(IsoWindows.Leer(d.FileName) ?? new IsoWindows { Ruta = d.FileName });
        }
    }

    int Agregar(IsoWindows x)
    {
        for (int i = 0; i < isos.Items.Count; i++) if (((IsoWindows)isos.Items[i]).Ruta.Equals(x.Ruta, StringComparison.OrdinalIgnoreCase)) return i;
        return isos.Items.Add(x);
    }

    void BuscarIso()
    {
        if (buscado) return;
        buscado = buscando = true; TextoBusqueda();
        new Thread((ThreadStart)delegate
        {
            // Un disco con millones de archivos tomaría minutos; lo cercano a la raíz ya se revisó.
            var reloj = Stopwatch.StartNew();
            IsoWindows.BuscarTodos(delegate { if (reloj.Elapsed.TotalSeconds > 45) corto = true; return cerrando || corto; }, delegate(IsoWindows x) { EnVentana(delegate { Agregar(x); TextoBusqueda(); }); });
            EnVentana(delegate { buscando = false; TextoBusqueda(); });
        }) { IsBackground = true }.Start();
    }

    void EnVentana(Action a)
    {
        try { if (!cerrando) BeginInvoke(a); } catch (InvalidOperationException) { }   // la ventana se cerró
    }

    void TextoBusqueda()
    {
        int n = isos.Items.Count;
        // Con varios, que lo elija la persona.
        if (!buscando && !manual && n == 1) isos.SelectedIndex = 0;
        string resto = corto ? " Si tienes otro en una subcarpeta, usa Elegir." : "";
        busqueda.Text = buscando ? "Buscando ISO de Windows 10 y 11 en tus discos..." + (n > 0 ? " Van " + n + "; ya puedes elegir." : "")
            : n == 0 ? "No encontré ISO de Windows 10 ni 11. Si tienes uno, usa Elegir."
            : n == 1 ? "Encontré 1 ISO." + resto : "Encontré " + n + " ISO. Elige uno de la lista." + resto;
    }

    void Listar()
    {
        var sb = new StringBuilder();
        Iniciar(null, "-Accion Discos", "Buscando pendrives", delegate(int codigo)
        {
            discos = new List<Usb>();
            try { discos = new JavaScriptSerializer().Deserialize<List<Usb>>(sb.ToString()) ?? discos; }
            catch (Exception) { detalle.AppendText("No se pudo leer la lista de discos: " + sb + "\r\n"); }
            Llenar(); estado.Text = "";
        }, sb);
    }

    void Llenar()
    {
        string antes = Elegido == null ? null : Elegido.Serie;
        usb.Items.Clear();
        foreach (var u in discos) if (u.Extraible == 1 || externos.Checked) usb.Items.Add(u);
        foreach (Usb u in usb.Items) if (u.Serie == antes) { usb.SelectedItem = u; break; }
        // Con varios conectados, que lo elija la persona.
        if (usb.SelectedIndex < 0 && usb.Items.Count == 1) usb.SelectedIndex = 0;
        Ajustar();
    }

    void Crear()
    {
        var u = Elegido; if (u == null) return;
        detalle.Clear();
        if (existente.Checked) { Motor("-Accion Preparar -Unidad " + u.Instalador.Substring(0, 1), "Preparando el pendrive", null); return; }
        string aviso = "Se borrará TODO el contenido de:\n\n" + u + "\n\nEsto no se puede deshacer. ¿Continuar?";
        if (MessageBox.Show(this, aviso, "Borrar el pendrive", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
        string fuente = w11.Checked ? "11" : w10.Checked ? "10" : ((IsoWindows)isos.SelectedItem).Ruta;
        Motor("-Accion Crear -Disco " + u.Numero + " -Serie " + Citar(u.Serie) + " -Fuente " + Citar(fuente) +
              " -Idioma " + ((Idioma)idioma.SelectedItem).Codigo + (conservar.Checked ? " -Conservar" : ""), "Creando el pendrive", delegate(int c) { Listar(); });
    }

    void VerInformes()
    {
        foreach (var u in discos) foreach (var l in (u.Letras ?? "").Split(' '))
        {
            string d = l + "\\ssdtector\\informes";
            if (l == "" || !Directory.Exists(d)) continue;
            var f = new DirectoryInfo(d).GetFiles("*.txt");
            if (f.Length == 0) continue;
            Array.Sort(f, delegate(FileInfo a, FileInfo b) { return string.CompareOrdinal(b.Name, a.Name); });
            detalle.Text = "Informe más reciente de " + f.Length + ": " + f[0].FullName + "\r\n" + File.ReadAllText(f[0].FullName).Replace("\r", "").Replace("\n", "\r\n");
            return;
        }
        detalle.Text = "No hay informes en los pendrives conectados. Se guardan al arrancar un equipo con el pendrive.";
    }

    static string Citar(string s)
    {
        // Comillas de línea de comandos de Windows; las barras finales se duplican.
        s = s.Replace("\"", ""); int n = 0; while (n < s.Length && s[s.Length - 1 - n] == '\\') n++;
        return "\"" + s + new string('\\', n) + "\"";
    }

    void Motor(string args, string texto, Action<int> fin) { Iniciar(null, args, texto, fin); }

    void Iniciar(string exe, string args, string texto, Action<int> fin, StringBuilder captura = null)
    {
        if (proceso != null) return;
        var i = new ProcessStartInfo();
        i.FileName = exe ?? Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        i.Arguments = exe != null ? args : "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + Citar(Path.Combine(dir, "ssdtector.ps1")) + " -Gui -Trabajo " + Citar(trabajo) + " " + args;
        i.UseShellExecute = false; i.CreateNoWindow = true; i.RedirectStandardOutput = i.RedirectStandardError = i.RedirectStandardInput = true;
        i.StandardOutputEncoding = Encoding.UTF8; i.WorkingDirectory = dir;
        // Evita que módulos de otra versión de PowerShell o del usuario se cuelen en un proceso con permisos.
        i.EnvironmentVariables["PSModulePath"] = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\Modules");
        var p = new Process(); p.StartInfo = i; cancelado = false; montado = null;
        string ultimo = "";
        DataReceivedEventHandler h = delegate(object o, DataReceivedEventArgs e)
        {
            if (e.Data == null) return;
            if (e.Data.StartsWith("@M|")) { montado = e.Data.Substring(3); return; }
            BeginInvoke((Action)delegate
            {
                if (e.Data.StartsWith("@P|"))
                {
                    var t = e.Data.Split(new[] { '|' }, 3); int v;
                    if (t.Length == 3 && int.TryParse(t[1], out v)) { barra.Value = Math.Max(0, Math.Min(100, v)); estado.Text = ultimo = t[2]; }
                }
                else if (captura != null) captura.Append(e.Data);
                else detalle.AppendText(e.Data + "\r\n");
            });
        };
        p.OutputDataReceived += h; p.ErrorDataReceived += h;
        proceso = p; barra.Value = 0; estado.ForeColor = SystemColors.ControlText; estado.Text = texto + "..."; Ajustar();
        try { p.Start(); }
        catch (Exception e) { proceso = null; estado.Text = "No se pudo iniciar: " + e.Message; Ajustar(); return; }
        p.StandardInput.Close(); p.BeginOutputReadLine(); p.BeginErrorReadLine();
        new Thread((ThreadStart)delegate
        {
            p.WaitForExit(); int c = p.ExitCode;
            if (cancelado) LimpiarCancelado(i.FileName);
            BeginInvoke((Action)delegate
            {
                proceso = null; p.Dispose();
                bool motor = exe == null, mal = cancelado || (motor && c != 0);
                string final = cancelado ? "Cancelado." : mal ? "No se pudo terminar. Revisa el detalle." : ultimo != "" ? ultimo : "Listo.";
                if (captura == null)
                {
                    estado.Text = final; estado.ForeColor = mal ? Color.FromArgb(176, 32, 32) : Color.FromArgb(16, 110, 40);
                    if (mal) barra.Value = 0;
                }
                Ajustar();
                if (fin != null)
                {
                    fin(c);
                    if (captura == null) { textoFinal = final; colorFinal = estado.ForeColor; }
                }
                if (captura != null && textoFinal != null) { estado.Text = textoFinal; estado.ForeColor = colorFinal; textoFinal = null; }
            });
        }) { IsBackground = true }.Start();
    }
    string textoFinal; Color colorFinal;

    void Cancelar()
    {
        if (MessageBox.Show(this, "Si el pendrive ya se estaba escribiendo, quedará incompleto y habrá que crearlo de nuevo. ¿Cancelar?", "Cancelar",
            MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) == DialogResult.Yes) Matar();
    }

    void Matar()
    {
        var p = proceso; if (p == null) return;
        cancelado = true;
        // El motor abre curl, wimlib y diskpart: se cierra el árbol completo.
        var i = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "taskkill.exe"), "/T /F /PID " + p.Id); i.CreateNoWindow = true; i.UseShellExecute = false;
        try { using (var k = Process.Start(i)) k.WaitForExit(10000); } catch (Exception) { }
    }

    // El motor cortado no alcanza a desmontar el ISO ni a borrar sus temporales.
    void LimpiarCancelado(string powershell)
    {
        try
        {
            var i = new ProcessStartInfo(powershell, "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + Citar(Path.Combine(dir, "ssdtector.ps1")) + " -Accion Soltar -Trabajo " + Citar(trabajo) + (montado == null ? "" : " -Fuente " + Citar(montado)));
            i.CreateNoWindow = true; i.UseShellExecute = false;
            i.EnvironmentVariables["PSModulePath"] = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\Modules");
            using (var k = Process.Start(i)) k.WaitForExit(30000);
        }
        catch (Exception) { }
    }

    // Una descarga cortada sirve para reanudar, pero ocupa varios GB.
    void OfrecerLimpieza()
    {
        long b = 0; var f = new DirectoryInfo(trabajo).GetFiles("*.esd*");
        foreach (var x in f) b += x.Length;
        if (b == 0 || MessageBox.Show(this, "Quedan " + (b / 1e9).ToString("N1") + " GB de descargas de Windows en este PC. ¿Borrarlas?\n\nSi las conservas, el próximo pendrive se crea más rápido.",
            "Descargas guardadas", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        foreach (var x in f) try { x.Delete(); } catch (Exception) { }
    }

    void AlCerrar(object o, FormClosingEventArgs e)
    {
        if (proceso == null) { if (e.CloseReason == CloseReason.UserClosing && !conservar.Checked) OfrecerLimpieza(); return; }
        if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Cancelar(); } else Matar();
    }
}

static class Program
{
    // Carpeta que solo administradores pueden modificar: desde ahí se ejecuta con permisos.
    static DirectorySecurity SoloAdmin()
    {
        var s = new DirectorySecurity(); s.SetAccessRuleProtection(true, false);
        var adm = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
        foreach (var x in new[] { adm, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null) })
            s.AddAccessRule(new FileSystemAccessRule(x, FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        s.SetOwner(adm); return s;
    }

    static void Extraer(string dir)
    {
        var a = Assembly.GetExecutingAssembly();
        foreach (var n in a.GetManifestResourceNames())
        {
            string p = Path.Combine(dir, n.Replace('/', '\\')); Directory.CreateDirectory(Path.GetDirectoryName(p));
            using (var e = a.GetManifestResourceStream(n)) using (var s = File.Create(p)) e.CopyTo(s);
        }
    }

    [STAThread]
    static int Main(string[] args)
    {
        bool primero;
        using (new Mutex(true, "ssdtector-pendrive", out primero))
        {
            Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
            if (!primero) { MessageBox.Show("ssdtector ya está abierto.", "ssdtector"); return 1; }
            string raiz = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ssdtector");
            string dir = Path.Combine(raiz, "app_" + Guid.NewGuid().ToString("N"));
            try
            {
                if (Directory.Exists(raiz))
                {
                    var dueno = Directory.GetAccessControl(raiz).GetOwner(typeof(SecurityIdentifier));
                    if ((File.GetAttributes(raiz) & FileAttributes.ReparsePoint) != 0 || !dueno.Equals(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null)))
                        throw new InvalidOperationException("La carpeta " + raiz + " no la creó ssdtector. Muévela o bórrala y abre el programa de nuevo.");
                    // Restos de una ejecución que se cortó.
                    foreach (var pat in new[] { "app_*", "ssdtector_*" }) foreach (var d in Directory.GetDirectories(raiz, pat)) try { Directory.Delete(d, true); } catch (Exception) { }
                }
                else Directory.CreateDirectory(raiz, SoloAdmin());
                Directory.CreateDirectory(dir, SoloAdmin()); Extraer(dir);
                Application.Run(new Ventana(dir, raiz));
                return 0;
            }
            catch (Exception e) { MessageBox.Show(e.Message, "ssdtector", MessageBoxButtons.OK, MessageBoxIcon.Error); return 1; }
            finally { try { if (Directory.Exists(dir)) Directory.Delete(dir, true); } catch (Exception) { } }
        }
    }
}
