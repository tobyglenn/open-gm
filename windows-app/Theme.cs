using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace OpenGM;

/// What the app remembers about itself. Workouts and notes live with the server, not here.
sealed class Prefs
{
    public string Palette { get; set; } = "original";
    public string Appearance { get; set; } = "system";
    public string Section { get; set; } = "today";
    public int WeekStart { get; set; } = (int)System.Globalization.CultureInfo.CurrentCulture.DateTimeFormat.FirstDayOfWeek == 0 ? 0 : 1;   // 0 is Sunday, 1 is Monday
    public int Weeks { get; set; } = 12;
    public double Width { get; set; } = 1280;
    public double Height { get; set; } = 820;
    public Dictionary<string, DateTime> DebugConnections { get; set; } = [];   // when each Gym Monster was last reached over wireless debugging

    public static string Folder => Environment.GetEnvironmentVariable("OPENGM_DATA_DIR") is { Length: > 0 } given ? given : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OpenGM");
    private static string File => Path.Combine(Folder, "app-settings.json");
    public static Prefs Now { get; } = Read();

    private static Prefs Read()
    {
        try { return JsonSerializer.Deserialize<Prefs>(System.IO.File.ReadAllText(File)) ?? new(); } catch { return new(); }
    }
    public void Save()
    {
        try { Directory.CreateDirectory(Folder); System.IO.File.WriteAllText(File, JsonSerializer.Serialize(this)); } catch { /* a read-only profile still gets a working app */ }
    }
}

/// The app's colors, the same as in the Mac app. "Original" keeps the colors Open GM started with. Every other
/// theme is one hue run through the same lightness steps, so text stays equally readable in all of them.
static class Theme
{
    public static readonly Dictionary<string, (double Hue, double Surface, double Accent)> Tones = new()
    {
        ["original"] = (255, 0.018, 0), ["forest"] = (150, 0.030, 0.17), ["emerald"] = (178, 0.032, 0.13), ["ocean"] = (225, 0.036, 0.13), ["cobalt"] = (264, 0.050, 0.15),
        ["amethyst"] = (302, 0.050, 0.15), ["crimson"] = (12, 0.040, 0.16), ["amber"] = (70, 0.030, 0.15), ["slate"] = (255, 0.008, 0.03),
    };
    private static readonly (string Name, double Light, double Dark, uint Original)[] Surfaces =
    [
        ("Sidebar", 0.935, 0.200, 0x0F151D), ("Bar", 0.955, 0.225, 0x141B24), ("Detail", 0.970, 0.170, 0x0B1117),
        ("Card", 0.995, 0.232, 0x141B24), ("Alt", 0.945, 0.290, 0x1E2734), ("Border", 0.880, 0.345, 0x2C3848),
    ];

    public static bool Dark { get; private set; } = true;
    public static event Action? Changed;

    public static Dictionary<string, SolidColorBrush> Brushes(string palette, bool dark)
    {
        var t = Tones.GetValueOrDefault(palette, Tones["original"]);
        var all = Surfaces.ToDictionary(s => s.Name, s => Solid(dark ? palette == "original" ? Hex(s.Original) : Oklch(s.Dark, t.Surface, t.Hue)
                                                                     : Oklch(s.Light, t.Surface * (s.Light > 0.98 ? 0.15 : 0.45), t.Hue)));
        all["Green"] = Solid(Hex(dark ? 0x22C55Eu : 0x15803D)); all["Amber"] = Solid(Hex(dark ? 0xF59E0Bu : 0xB45309)); all["Red"] = Solid(Hex(dark ? 0xF87171u : 0xB91C1C));
        all["Ink"] = Solid(Hex(dark ? 0x0B1117u : 0xFFFFFF)); all["Text"] = Solid(Hex(dark ? 0xEEF1F5u : 0x15191F)); all["Muted"] = Solid(Hex(dark ? 0x9AA4B1u : 0x5A6370));
        all["Accent"] = palette == "original" ? all["Green"] : Solid(Oklch(dark ? 0.76 : 0.50, t.Accent, t.Hue));
        return all;
    }

    public static SolidColorBrush Get(string name) => (SolidColorBrush)Application.Current.Resources[name];
    public static SolidColorBrush Faint(string name, double opacity) { var b = new SolidColorBrush(Get(name).Color) { Opacity = opacity }; b.Freeze(); return b; }

    public static void Apply()
    {
        Dark = Prefs.Now.Appearance switch { "dark" => true, "light" => false, _ => WindowsIsDark() };
        foreach (var (name, brush) in Brushes(Prefs.Now.Palette, Dark)) Application.Current.Resources[name] = brush;
        Changed?.Invoke();
    }

    private static bool WindowsIsDark()
    {
        try { return Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is 0; } catch { return false; }
    }

    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(nint window, int what, ref int value, int size);
    /// The title bar follows the theme too.
    public static void PaintTitleBar(Window w)
    {
        var h = new WindowInteropHelper(w).Handle;
        if (h == 0) return;
        int dark = Dark ? 1 : 0, c = Ref(Get("Sidebar").Color), text = Ref(Get("Text").Color);
        DwmSetWindowAttribute(h, 20, ref dark, 4); DwmSetWindowAttribute(h, 35, ref c, 4); DwmSetWindowAttribute(h, 36, ref text, 4);   // the last two need Windows 11
        static int Ref(Color c) => c.R | c.G << 8 | c.B << 16;
    }

    private static SolidColorBrush Solid(Color c) { var b = new SolidColorBrush(c); b.Freeze(); return b; }
    private static Color Hex(uint v) => Color.FromRgb((byte)(v >> 16), (byte)(v >> 8), (byte)v);

    /// OKLCH: equal lightness looks equally light in every hue.
    private static Color Oklch(double l, double c, double hue)
    {
        double a = c * Math.Cos(hue * Math.PI / 180), b = c * Math.Sin(hue * Math.PI / 180);
        double x = Math.Pow(l + 0.3963377774 * a + 0.2158037573 * b, 3), y = Math.Pow(l - 0.1055613458 * a - 0.0638541728 * b, 3), z = Math.Pow(l - 0.0894841775 * a - 1.2914855480 * b, 3);
        static byte Channel(double v) { v = Math.Clamp(v, 0, 1); return (byte)Math.Round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * Math.Pow(v, 1 / 2.4) - 0.055)); }
        return Color.FromRgb(Channel(4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z), Channel(-1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z), Channel(-0.0041960863 * x - 0.7034186147 * y + 1.7076147010 * z));
    }
}
