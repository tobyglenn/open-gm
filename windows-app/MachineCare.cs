using System.Windows.Threading;

namespace OpenGM;

/// The setup files packed with this app, and the care of the helper while the app is open.
static class MachineCare
{
    private static readonly string android = Path.Combine(AppContext.BaseDirectory, "Android"), adbFile = Path.Combine(AppContext.BaseDirectory, "adb", "adb.exe");
    public static readonly string Apk = Path.Combine(android, "open-gm-helper.apk");
    private static readonly string[] facts = Text(Path.Combine(android, "helper-version.txt")).Split(' ', StringSplitOptions.RemoveEmptyEntries);   // version, build number
    public static readonly string Packed = facts.Length == 2 ? facts[0] : "";
    public static readonly int Build = facts.Length == 2 && int.TryParse(facts[1], out var n) ? n : 0;
    /// A small download can come without these. The written guide is used then.
    public static bool Ready => Packed.Length > 0 && File.Exists(Apk) && File.Exists(adbFile);
    private static readonly Adb adb = new(adbFile);
    public static readonly MachineLink Link = new(adb.Run);

    private static readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(20) };
    private static int failures; private static DateTime next; private static bool looking;
    /// Setup and care never use the connection at the same time.
    public static bool Busy;
    public static string Status = "";

    private static string Text(string file) { try { return File.ReadAllText(file).Trim(); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return ""; } }
    public static void Start() { if (!Ready) return; timer.Tick += async (_, _) => await Look(); timer.Start(); }
    public static void Stop() { timer.Stop(); adb.Stop(); }

    public static async Task<HelperReading?> Read()
    {
        try
        {
            var health = await Hub.Shared.Api("helper/health");
            if (health["status"].Text != "ok") return null;
            var state = await Hub.Shared.Api("helper/state");
            J scan = default;
            if (health["capabilities"]["accessibility"].Bool) try { scan = await Hub.Shared.Api("helper/scan"); } catch (HubError) { }
            return HelperReading.From(health, state, scan);
        }
        catch (HubError) { return null; }
    }

    private static async Task<bool> Open(bool on) { try { return (await Hub.Shared.Api("helper/debugging", "POST", new { enabled = on }))["ok"].Bool; } catch (HubError) { return false; } }
    public static void Connected(string host) { Prefs.Now.DebugConnections[host] = DateTime.UtcNow; Prefs.Now.Save(); }

    public static async Task Do(CareJob job, string host)
    {
        await Link.Care(job, host, Apk, Build, Open, Read);
        Connected(host);
    }

    private static async Task Look()
    {
        var host = Hub.Shared["helper/config"]["host"].Text;
        if (looking || Busy || DateTime.UtcNow < next) return;
        looking = true;
        try
        {
            if (host.Length == 0) host = (await Hub.Shared.Api("helper/config"))["host"].Text;
            if (!MachineLink.Local(host) || await Read() is not { } r || Busy) return;
            if (CareRules.Next(r, Build, Prefs.Now.DebugConnections.TryGetValue(host, out var last) ? last : null, DateTime.UtcNow) is not { } job) { failures = 0; Say(""); return; }
            Busy = true;
            Say(job switch { CareJob.Update => "Updating the helper on your Gym Monster…", CareJob.Touch => "Starting touch control again…", _ => "" });
            try { await Do(job, host); failures = 0; Say(""); }
            catch (HubError e) { failures++; Say(e.Message); }
            finally { Busy = false; }
        }
        catch (HubError) { }
        finally { next = DateTime.UtcNow + CareRules.Delay(failures); looking = false; }
    }
    private static void Say(string text) { if (Status == text) return; Status = text; Hub.Shared.Touch(); }
}
