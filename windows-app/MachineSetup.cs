using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace OpenGM;

// Sets up a Gym Monster and looks after its helper, as the Mac app does. Nothing here needs a window, so it is tested on any computer.

/// What the helper says about itself, and what that allows.
readonly record struct HelperReading(string Version, bool Screen, bool Touch, bool Bluetooth, bool CanOpen, bool SelfCare, string Page, bool? WeightOn, bool Scanning)
{
    /// An update takes the helper away for some seconds, so the weight has to be known to be off. Not known is not off.
    public bool SafeToUpdate => WeightOn == false || Page == "home" && WeightOn != true;
    public bool OlderThan(string packed) => Version.Length > 0 && packed.Length > 0 && Compare(Version, packed) < 0;

    public static HelperReading From(J health, J state, J scan)
    {
        var on = health["capabilities"];
        bool? weight = state["weight_on"].Node?.GetValueKind() switch { System.Text.Json.JsonValueKind.True => true, System.Text.Json.JsonValueKind.False => false, _ => null };
        return new(health["version"].Text, on["accessibility"].Bool, on["touch"].Bool, on["bluetooth"].Bool, on["remote_care"].Bool, on["self_care"].Bool, state["page"].Text, weight, scan["state"].Text == "running");
    }

    public static int Compare(string a, string b)
    {
        static int[] Parts(string s) => s.Split('.', '-').Select(x => int.TryParse(x, out var n) ? n : 0).ToArray();
        int[] x = Parts(a), y = Parts(b);
        for (var i = 0; i < Math.Max(x.Length, y.Length); i++) { var c = x.ElementAtOrDefault(i).CompareTo(y.ElementAtOrDefault(i)); if (c != 0) return c; }
        return 0;
    }
}

enum CareJob { Update, Touch, Pairing }

static class CareRules
{
    /// Android forgets a paired computer after 7 days without a connection.
    public static readonly TimeSpan PairingAge = TimeSpan.FromDays(3);

    public static CareJob? Next(HelperReading r, string packed, DateTime? lastConnection, DateTime now)
    {
        if (!r.CanOpen || r.Scanning || r.Version.Length == 0) return null;
        if (r.OlderThan(packed) && r.SafeToUpdate) return CareJob.Update;
        if (r.Screen && !r.Touch && !r.SelfCare) return CareJob.Touch;   // a helper that can do it itself is left to it
        if (now - (lastConnection ?? DateTime.MinValue) > PairingAge) return CareJob.Pairing;
        return null;
    }

    /// How long to wait after so many failures in a row.
    public static TimeSpan Delay(int failures) => TimeSpan.FromSeconds(failures == 0 ? 20 : new[] { 60, 180, 600, 1800 }[Math.Min(failures, 4) - 1]);
}

/// A machine that Android's wireless debugging announces on this network.
sealed record Seen(string Name, bool Pairing, string Host, int Port)
{
    /// Reads "adb mdns services": name, kind and address on each line.
    public static List<Seen> Read(string output)
    {
        var all = new List<Seen>();
        foreach (var line in output.Split('\n'))
        {
            var c = line.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            if (c.Length != 3 || !(c[1].StartsWith("_adb-tls-pairing._tcp") || c[1].StartsWith("_adb-tls-connect._tcp"))) continue;
            var at = c[2].LastIndexOf(':');
            if (at < 1 || !MachineLink.Local(c[2][..at]) || !ushort.TryParse(c[2][(at + 1)..], out var port) || port == 0) continue;
            all.Add(new(c[0], c[1].Contains("pairing"), c[2][..at], port));
        }
        return all;
    }
}

/// Runs the adb that comes with Open GM, with its own server, so it does not disturb another adb on this PC.
sealed class Adb(string file, int serverPort = 15137)
{
    private bool started;
    private readonly SemaphoreSlim gate = new(1, 1);

    private ProcessStartInfo Info(IEnumerable<string> args, bool read)
    {
        var info = new ProcessStartInfo(file) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = read, RedirectStandardError = read };
        if (read) info.StandardOutputEncoding = info.StandardErrorEncoding = Encoding.UTF8;
        foreach (var a in args) info.ArgumentList.Add(a);
        var env = info.Environment;
        env["ANDROID_ADB_SERVER_PORT"] = serverPort.ToString(); env["ADB_USB"] = "0"; env["ADB_EMU"] = "0"; env["ADB_MDNS_AUTO_CONNECT"] = "0"; env.Remove("ADB_TRACE"); env.Remove("ANDROID_SERIAL");
        return info;
    }

    public async Task<(int Code, string Text)> Run(string[] args, double seconds)
    {
        await gate.WaitAsync();
        try { if (!started) { await Start(); started = true; } } finally { gate.Release(); }
        using var p = new Process { StartInfo = Info(args, true) };
        var text = new StringBuilder();
        void Take(object _, DataReceivedEventArgs e) { if (e.Data != null) lock (text) text.Append(e.Data).Append('\n'); }
        p.OutputDataReceived += Take; p.ErrorDataReceived += Take;
        p.Start(); p.BeginOutputReadLine(); p.BeginErrorReadLine();
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(seconds));
        try { await p.WaitForExitAsync(limit.Token); }
        catch (OperationCanceledException) { try { p.Kill(true); } catch (InvalidOperationException) { } return (-1, "The Gym Monster did not answer in time."); }
        lock (text) return (p.ExitCode, text.ToString().Trim());
    }

    /// The server outlives this call and would keep our pipe open, so it is started without one.
    private async Task Start()
    {
        using var p = Process.Start(Info(["start-server"], false)) ?? throw new HubError("adb could not start.");
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        try { await p.WaitForExitAsync(limit.Token); } catch (OperationCanceledException) { throw new HubError("adb could not start. Security software may be blocking it."); }
    }

    public void Stop()
    {
        if (!started) return;
        started = false;
        try { using var p = Process.Start(Info(["kill-server"], false)); p?.WaitForExit(3000); } catch (System.ComponentModel.Win32Exception) { }
    }
}

/// The conversation with one Gym Monster over wireless debugging.
sealed class MachineLink(Func<string[], double, Task<(int Code, string Text)>> adb, Func<double, Task>? pause = null)
{
    public const string Package = "com.opengm.helper";
    // The same commands as on the Mac and in shared-android/HelperShell.kt. Android can undo it while it is still noticing a new app, so this looks again and repeats.
    public const string ScreenControl = "s=com.opengm.helper/com.opengm.helper.SpeedianceAccessibilityService; for i in 1 2 3 4; do c=$(settings get secure enabled_accessibility_services); "
        + "case \"$c\" in *com.opengm.helper/*) ;; null|'') settings put secure enabled_accessibility_services $s;; *) settings put secure enabled_accessibility_services \"$c:$s\";; esac; settings put secure accessibility_enabled 1; sleep 2; case \"$(settings get secure enabled_accessibility_services)\" in *com.opengm.helper/*) exit 0;; esac; done; exit 1";
    public const string StartTouchLine = "u=$(pm list packages -U com.opengm.helper | sed -n 's/^package:com.opengm.helper uid://p'); p=$(pm path com.opengm.helper | head -1 | cut -d: -f2); "
        + "[ -n \"$u\" ] && [ -n \"$p\" ] && (CLASSPATH=$p setsid app_process / --nice-name=opengm-touch com.opengm.helper.TouchServer $u </dev/null >/dev/null 2>&1 &)";

    public sealed record Machine(string Host, string Serial, string Name, bool HasHelper);
    private readonly Func<double, Task> pause = pause ?? (s => Task.Delay(TimeSpan.FromSeconds(s)));

    public static bool Local(string host) => IPAddress.TryParse(host, out var a) && a.AddressFamily == AddressFamily.InterNetwork && a.ToString() == host && a.GetAddressBytes() is var b
        && (b[0] is 10 or 127 || b[0] == 172 && b[1] is >= 16 and <= 31 || b[0] == 192 && b[1] == 168 || b[0] == 169 && b[1] == 254);
    private static string Serial(string host, int port) => Local(host) && port is > 0 and < 65536 ? $"{host}:{port}" : throw new HubError("Use the Gym Monster's own address, such as 192.168.1.50, and the port it shows.");
    public static string NewCode() => RandomNumberGenerator.GetString("abcdefghijkmnpqrstuvwxyz23456789", 16);
    private static string Last(string s) => s.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).LastOrDefault() ?? "no answer";

    public async Task<List<Seen>> Look() => Seen.Read((await adb(["mdns", "services"], 10)).Text);

    public async Task Pair(string host, int port, string typed)
    {
        var code = string.Concat(typed.Where(char.IsAsciiDigit));
        if (code.Length != 6) throw new HubError("The code has 6 digits.");
        var (status, text) = await adb(["pair", Serial(host, port), code], 30);
        if (status != 0 || !text.Contains("successfully paired", StringComparison.OrdinalIgnoreCase))
            throw new HubError($"Pairing did not work. The code changes each time the box opens, so check it and try again. ({Last(text).Replace(code, "******")})");
    }

    /// A box that was closed stays announced for a while, so each port is tried until one is open.
    public async Task PairAny(string host, IReadOnlyList<int> ports, string typed)
    {
        for (var i = 0; ; i++)
        {
            try { await Pair(host, ports[i], typed); return; }
            catch (HubError e) when (i + 1 < ports.Count && (e.Message.Contains("start pairing client", StringComparison.OrdinalIgnoreCase) || e.Message.Contains("refused", StringComparison.OrdinalIgnoreCase))) { }
        }
    }

    /// The connection port is announced separately and changes each time. An old one can stay announced for minutes, so each is tried until the machine answers.
    public async Task<Machine> Connect(string host, int? port = null, int tries = 20)
    {
        var refused = false;
        for (var i = 0; i < tries; i++)
        {
            var ports = port is { } p ? [p] : (await Look()).Where(s => !s.Pairing && s.Host == host).Select(s => s.Port).Distinct().ToList();
            foreach (var serial in ports.Select(x => Serial(host, x)))
            {
                var (_, said) = await adb(["connect", serial], 15);
                if (said.Contains("authenticate", StringComparison.OrdinalIgnoreCase) || said.Contains("unauthorized", StringComparison.OrdinalIgnoreCase)) refused = true;
                var (ok, state) = await adb(["-s", serial, "get-state"], 8);
                if (ok == 0 && Last(state) == "device")
                {
                    var (named, name) = await Shell(serial, "echo $(getprop ro.product.manufacturer) $(getprop ro.product.model), Android $(getprop ro.build.version.release)");
                    if (named == 0 && name.Length > 0) return new(host, serial, name, (await Shell(serial, "pm list packages " + Package)).Text.Contains(Package));
                }
                await adb(["disconnect", serial], 8);
            }
            if (port != null && i >= 2) break;
            await pause(1);
        }
        throw new HubError(refused ? "The Gym Monster does not know this PC. Pair it with a code first."
            : port == null ? "The Gym Monster did not announce its connection port. Enter the port from the Wireless debugging page by hand." : "Could not connect. Check the address and the port on the Wireless debugging page.");
    }

    private Task<(int Code, string Text)> Shell(string serial, string line, double seconds = 15) => adb(["-s", serial, "shell", line], seconds);
    public Task Leave(string serial) => adb(["disconnect", serial], 8);

    /// Installs or updates the helper and gives it what it needs. An empty [token] keeps the pairing code it has. False when screen control still has to be turned on by hand.
    public async Task<bool> Install(string serial, string apk, string token)
    {
        if (token.Length > 0 && !Regex.IsMatch(token, "^[A-Za-z0-9_-]{8,256}$")) throw new HubError("The pairing code has characters that cannot be sent.");
        await Put(serial, apk);
        await Shell(serial, $"appops set {Package} SYSTEM_ALERT_WINDOW allow");
        await Shell(serial, $"pm grant {Package} android.permission.WRITE_SECURE_SETTINGS");
        var screen = (await Shell(serial, ScreenControl)).Code == 0;
        var (code, text) = await Shell(serial, $"am start --activity-clear-top -n {Package}/.SetupActivity" + (token.Length > 0 ? " --es pairing_token " + token : ""));
        if (code != 0 || text.Contains("Error")) throw new HubError("The helper installed but did not open. Open it on the Gym Monster, then try again.");
        await StartTouch(serial);
        return screen;
    }

    private async Task Put(string serial, string apk)
    {
        var (code, text) = await adb(["-s", serial, "install", "-r", apk], 180);
        if (code == 0 && text.Split('\n').Any(l => l.Trim() == "Success")) return;
        throw new HubError(text.Contains("UPDATE_INCOMPATIBLE") || text.Contains("signatures do not match")
            ? "The helper on the Gym Monster comes from someone else, so it was left alone. Update it from where you got it."
            : $"The helper did not install. ({Last(text)})");
    }

    public async Task StartTouch(string serial)
    {
        var (code, text) = await Shell(serial, StartTouchLine);
        if (code != 0) throw new HubError($"Touch control did not start. ({Last(text)})");
    }

    /// Has the helper open Wireless debugging for a moment, does one job, and has it closed again whatever happens.
    public async Task Care(CareJob job, string host, string apk, string packed, Func<bool, Task<bool>> open, Func<Task<HelperReading?>> read)
    {
        if (!await open(true)) throw new HubError("The Gym Monster did not open a connection for this PC.");
        string? serial = null;
        try
        {
            serial = (await Connect(host)).Serial;
            if (job == CareJob.Pairing) return;
            async Task<bool> Until(int tries, Func<HelperReading, bool> good)
            {
                for (var i = 0; i < tries; i++) { if (await read() is { } r && good(r)) return true; await pause(1); }
                return false;
            }
            if (job == CareJob.Update)
            {
                if (await read() is not { SafeToUpdate: true, Scanning: false } before) throw new HubError("The helper update waits until the weight is off.");
                await Put(serial, apk);
                if (!await Until(20, r => r.Version == packed && (r.Screen || !before.Screen)) && before.Screen)
                {
                    await Shell(serial, ScreenControl);   // Android can drop a service during an update; put back what was on
                    if (!await Until(10, r => r.Version == packed && r.Screen)) throw new HubError("The helper was updated but did not start again. Open Open GM Helper on the Gym Monster.");
                }
                if (!before.Screen) return;
            }
            await StartTouch(serial);
            if (!await Until(12, r => r.Touch)) throw new HubError("Touch control did not start.");
        }
        finally
        {
            await open(false);
            if (serial != null) await Leave(serial);
        }
    }
}
