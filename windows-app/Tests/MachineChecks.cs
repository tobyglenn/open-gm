using OpenGM;

/// Setup and care of the helper, against a pretend adb. Set OPENGM_LIVE_ADB, _PORT and optionally _CODE to run it on a test device as well.
static class MachineChecks
{
    public static async Task Run(Action<bool, string> check)
    {
        async Task Fails(Func<Task> work, string part) { try { await work(); } catch (HubError e) { check(e.Message.Contains(part), $"Expected “{part}”, saw “{e.Message}”"); return; } throw new InvalidOperationException($"Should have failed: {part}"); }

        var list = Seen.Read("List of discovered mdns services\nadb-A\t_adb-tls-pairing._tcp\t192.168.1.5:37123\nadb-A\t_adb-tls-connect._tcp.\t192.168.1.5:41234\r\nadb-B\t_adb-tls-connect._tcp\t8.8.8.8:41234\nadb-C _adb._tcp 192.168.1.6:5555\n");
        check(list.SequenceEqual([new Seen("adb-A", true, "192.168.1.5", 37123), new Seen("adb-A", false, "192.168.1.5", 41234)]), "Announced machines");

        J Json(string s) => new(System.Text.Json.Nodes.JsonNode.Parse(s));
        HelperReading Reading(int build = 38, string on = "\"accessibility\":true,\"touch\":true,\"remote_care\":true", string state = "{\"weight_on\":false}", string scan = "{}") =>
            HelperReading.From(Json("{\"version\":\"1.0.0\"" + (build > 0 ? $",\"build\":{build}" : "") + ",\"capabilities\":{" + on + "}}"), Json(state), Json(scan));
        const string off = "\"accessibility\":true,\"touch\":false,\"remote_care\":true";
        var now = new DateTime(2026, 12, 30); DateTime? recent = now.AddDays(-1);
        check(CareRules.Next(Reading(), 38, recent, now) == null, "Nothing to do");
        check(CareRules.Next(Reading(37), 40, recent, now) == CareJob.Update, "Update when newer");
        check(CareRules.Next(Reading(40), 39, recent, now) == null, "Never install an older helper");
        check(CareRules.Next(Reading(0), 32, recent, now) == CareJob.Update, "1.0.0 replaces the test versions numbered above it");
        check(CareRules.Next(Reading(37, state: "{\"weight_on\":true,\"page\":\"home\"}"), 38, recent, now) == null, "No update with the weight on");
        check(CareRules.Next(Reading(37, state: "{\"weight_on\":null}"), 38, recent, now) == null, "No update while the weight is not known");
        check(CareRules.Next(Reading(37, state: "{\"page\":\"home\"}"), 38, recent, now) == CareJob.Update, "Update on the home page");
        check(CareRules.Next(Reading(37, scan: "{\"state\":\"running\"}"), 38, recent, now) == null, "No update during a scan");
        check(CareRules.Next(Reading(on: off), 38, recent, now) == CareJob.Touch, "Touch control comes back");
        check(CareRules.Next(Reading(on: off + ",\"self_care\":true"), 38, recent, now) == null, "A helper that can do it itself is left to it");
        check(CareRules.Next(Reading(on: "\"accessibility\":true,\"touch\":false"), 38, recent, now) == null, "An old helper cannot be reached");
        check(CareRules.Next(Reading(), 38, now.AddDays(-4), now) == CareJob.Pairing && CareRules.Next(Reading(), 38, null, now) == CareJob.Pairing, "Connect before Android forgets this PC");
        check(CareRules.Delay(0).TotalSeconds == 20 && CareRules.Delay(9).TotalSeconds == 1800, "Waits longer after failures");

        // A pretend Gym Monster behind a pretend adb.
        var log = new List<string>(); var version = 37; var touch = false; var install = "Performing Streamed Install\nSuccess"; var paired = true;
        Task<(int, string)> Fake(string[] a, double _)
        {
            var line = string.Join(' ', a); log.Add(line);
            return Task.FromResult(line switch
            {
                "mdns services" => (0, "x\t_adb-tls-connect._tcp\t192.168.1.5:40000\nx\t_adb-tls-connect._tcp\t192.168.1.5:41234\nother\t_adb-tls-connect._tcp\t192.168.1.9:41234"),
                "pair 192.168.1.5:37123 123456" => (0, "Successfully paired to 192.168.1.5:37123 [guid=adb-A]"),
                "connect 192.168.1.5:41234" => (0, paired ? "connected to 192.168.1.5:41234" : "failed to authenticate to 192.168.1.5:41234"),
                "-s 192.168.1.5:41234 get-state" when paired => (0, "device"),
                _ when line.EndsWith("get-state") => (1, "error: device not found"),
                "pair 192.168.1.5:37000 123456" => (1, "error: protocol fault: Unable to start pairing client."),
                _ when a[0] == "pair" => (1, $"Failed: Wrong password or connection was dropped. {a[2]}"),
                _ when line.Contains("getprop") => (0, "Speediance Gym, Android 13"),
                _ when line.Contains("pm list packages com.opengm.helper") => (0, "package:com.opengm.helper"),
                _ when a.Contains("install") => Installed(),
                _ when line.Contains("TouchServer") => Touched(),
                _ => (0, ""),
            });
        }
        (int, string) Installed() { if (install.EndsWith("Success")) version = 38; return (install.EndsWith("Success") ? 0 : 1, install); }
        (int, string) Touched() { touch = true; return (0, ""); }
        var link = new MachineLink(Fake, _ => Task.CompletedTask);
        await link.Pair("192.168.1.5", 37123, "123 456"); check(true, "Pairs with a code typed with a space");
        log.Clear(); await link.PairAny("192.168.1.5", [37000, 37123], "123456"); check(log.Count == 2, "Skips a code box that was closed");
        log.Clear(); await Fails(() => link.PairAny("192.168.1.5", [37123, 37000], "111111"), "did not work"); check(log.Count == 1, "Tries a wrong code once");
        await Fails(() => link.Pair("192.168.1.5", 37123, "12345"), "6 digits");
        await Fails(() => link.Pair("8.8.8.8", 37123, "123456"), "own address");
        await Fails(() => link.Pair("192.168.1.5", 37123, "654321"), "******");
        var m = await link.Connect("192.168.1.5"); check(m is { Serial: "192.168.1.5:41234", HasHelper: true, Name: "Speediance Gym, Android 13" }, "Skips a port that has closed");
        check(!log.Any(l => l.Contains("192.168.1.9")), "Never touches another device");
        log.Clear(); check(await link.Install(m.Serial, "h.apk", "goodcode22334455"), "Install"); check(log.Count(l => l.Contains("--es pairing_token goodcode22334455")) == 1 && log[^1].Contains("TouchServer"), "Sets the code, then starts touch control");
        log.Clear(); await link.Install(m.Serial, "h.apk", ""); check(!log.Any(l => l.Contains("pairing_token")), "Keeps the code it has");
        await Fails(() => link.Install(m.Serial, "h.apk", "bad code; rm -rf /"), "cannot be sent");
        check(MachineLink.NewCode() is { Length: 16 } made && made != MachineLink.NewCode(), "New codes");

        var doors = new List<bool>(); Task<bool> Open(bool on) { doors.Add(on); return Task.FromResult(true); }
        Task<HelperReading?> Read() => Task.FromResult<HelperReading?>(Reading(version, touch ? "\"accessibility\":true,\"touch\":true,\"remote_care\":true" : off));
        version = 37; touch = false; log.Clear();
        await link.Care(CareJob.Update, "192.168.1.5", "h.apk", 38, Open, Read);
        check(version == 38 && touch && doors.SequenceEqual([true, false]) && log[^1] == "disconnect 192.168.1.5:41234", "Updates, starts touch control and closes the door");
        doors.Clear(); install = "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match]";
        await Fails(() => link.Care(CareJob.Update, "192.168.1.5", "h.apk", 39, Open, Read), "someone else"); check(doors.SequenceEqual([true, false]), "Closes the door after a failure");
        doors.Clear(); log.Clear();
        await Fails(() => link.Care(CareJob.Update, "192.168.1.5", "h.apk", 39, Open, () => Task.FromResult<HelperReading?>(Reading(state: "{\"weight_on\":true}"))), "weight is off"); check(!log.Any(l => l.Contains("install")), "Checks the weight again just before installing");
        paired = false; doors.Clear(); await Fails(() => link.Care(CareJob.Touch, "192.168.1.5", "h.apk", 38, Open, Read), "does not know this PC"); check(doors.SequenceEqual([true, false]), "Closes the door when refused");
        doors.Clear(); await Fails(() => link.Care(CareJob.Touch, "192.168.1.5", "", 0, on => { doors.Add(on); return Task.FromResult(false); }, Read), "did not open"); check(doors.SequenceEqual([true]), "Does nothing when the helper says no");

        if (Environment.GetEnvironmentVariable("OPENGM_LIVE_ADB") is { Length: > 0 } file) await Live(file, check);
    }

    private static async Task Live(string file, Action<bool, string> check)
    {
        static string Env(string name) => Environment.GetEnvironmentVariable("OPENGM_LIVE_" + name) ?? "";
        var adb = new Adb(file, 15149); var link = new MachineLink(adb.Run);
        try
        {
            await link.Look();
            if (Env("CODE").Length > 0) { await link.Pair("127.0.0.1", int.Parse(Env("PAIR_PORT")), Env("CODE")); Console.WriteLine("live: paired"); }
            var m = await link.Connect("127.0.0.1", int.Parse(Env("PORT"))); Console.WriteLine($"live: connected to {m.Name}, helper there: {m.HasHelper}");
            check(await link.Install(m.Serial, Env("APK"), Env("TOKEN")), "Live install"); Console.WriteLine("live: installed, screen control and touch control started");
            await link.Leave(m.Serial);
        }
        finally { adb.Stop(); }
    }
}
