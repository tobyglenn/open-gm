using System.Windows;

namespace OpenGM;

/// Setting up a Gym Monster from this PC, on the Gym Monster page.
sealed partial class MachinePage
{
    private static readonly string[] steps = ["Open the machine's settings", "Pair with its code", "Install the helper", "Finish on the machine"];
    private bool setup, logo, byHand, searching; private int step = 1; private string pick = "", did = "";
    private List<Seen> seen = []; private MachineLink.Machine? machine; private HelperReading? reading; private J scan;

    private List<string> Codes => seen.Where(s => s.Pairing).Select(s => s.Host).Distinct().ToList();

    /// Looks for machines that show a code, and reads the helper once there is one.
    private async Task LookForMachine()
    {
        if (searching || MachineCare.Busy || !MachineCare.Ready) return;
        searching = true;
        try
        {
            if (setup && step == 2 && !byHand)
            {
                var now = await MachineCare.Link.Look();
                if (!now.SequenceEqual(seen)) { seen = now; Draw(); }
            }
            if (!setup && state.Exists || setup && step == 4)
            {
                var now = await MachineCare.Read(); J s = default;
                if (now?.Screen == true) try { s = await hub.Api("helper/scan"); } catch (HubError) { }
                if (now != reading || s.Node?.ToJsonString() != scan.Node?.ToJsonString()) { reading = now; scan = s; Draw(); }
            }
        }
        catch (HubError e) { if (did != e.Message) { did = e.Message; Draw(); } }
        finally { searching = false; }
    }

    private void Work(string doing, Func<Task> job) => Run(async () =>
    {
        if (MachineCare.Busy) throw new HubError("Open GM is already working on the Gym Monster. Try again in a moment.");
        MachineCare.Busy = true; did = doing; Draw();
        try { await job(); did = ""; }
        catch { did = ""; throw; }
        finally { MachineCare.Busy = false; }
    });

    private static int? Port(string text) => text.Trim().Length == 0 ? null : ushort.TryParse(text.Trim(), out var p) && p > 0 ? p : throw new HubError("Check the port numbers.");
    private string Target() => byHand ? Val("setup-host").Trim() : Codes.Contains(pick) ? pick : Codes.FirstOrDefault() ?? "";

    private void PairMachine() => Work("Pairing…", async () =>
    {
        var host = Target();
        if (!byHand) seen = await MachineCare.Link.Look();
        List<int> ports = byHand ? Port(Val("setup-pair")) is { } typed ? [typed] : [] : [.. seen.Where(s => s.Pairing && s.Host == host).Select(s => s.Port)];
        if (host.Length == 0 || ports.Count == 0) throw new HubError("The Gym Monster is not showing a code yet. Open “Pair device with pairing code” and leave it open.");
        await MachineCare.Link.PairAny(host, ports, Val("setup-code"));
        Clear("setup-code");
        did = "Paired. Connecting…"; Draw();
        await Reach(host);
    });
    private async Task Reach(string host)
    {
        machine = await MachineCare.Link.Connect(host, byHand ? Port(Val("setup-connect")) : null);
        MachineCare.Connected(host); step = 3;
    }

    private void InstallHelper(MachineLink.Machine m) => Work("Installing Open GM Helper…", async () =>
    {
        // The same machine keeps its code, so phones and other computers stay paired.
        var old = hub["helper/config"]; var same = old["host"].Text == m.Host && old["token"].Text.Length > 0;
        var code = same ? "" : MachineLink.NewCode();
        var screen = await MachineCare.Link.Install(m.Serial, MachineCare.Apk, code);
        if (!same)
        {
            connectionRevision++;
            var receipt = await hub.Api("helper/config", "PUT", new { host = m.Host, port = 8765, token = code, encrypted = false });
            if (!receipt["saved"].Bool) throw new HubError("The helper is installed, but this PC could not save the connection. Enter the address and code from the machine under Connection.");
            await hub.Load("helper/config");
        }
        step = 4; state = default; last = "";
        hub.Say(screen ? "The helper is installed and this PC is connected to it." : "Installed. Now turn on screen control on the Gym Monster.", !screen);
    });

    private void StartTouch() => Work("Starting touch control…", async () =>
    {
        if (reading?.SelfCare == true) try { if ((await hub.Api("helper/touch/start", "POST"))["ok"].Bool) { hub.Say("Touch control is on."); return; } } catch (HubError) { }
        await MachineCare.Do(CareJob.Touch, hub["helper/config"]["host"].Text); hub.Say("Touch control is on.");
    });
    private void UpdateHelper() => Work("Updating the helper…", async () => { await MachineCare.Do(CareJob.Update, hub["helper/config"]["host"].Text); hub.Say("The helper is up to date."); });

    private void Scan(bool all) => hub.Ask("Scan Speediance's screens? The Gym Monster opens its own pages for a few minutes and never turns the weight on. Keep your hands off the handles and stay near it. Check its language afterwards.", "Scan",
        async () => { scan = await hub.Api("helper/scan", "POST", new { only_current = !all }); hub.Say("Scanning. You can watch it on the Gym Monster."); }, danger: false);

    private static UIElement Lines(params string[] lines) => Ui.Col(6, lines.Select((l, i) => (UIElement)Ui.Text($"{i + 1}.  {l}")));

    private UIElement SetupCard()
    {
        var free = !MachineCare.Busy;
        UIElement?[] now = step switch
        {
            1 => [Ui.Switch("Gym Monster 1 with Speediance older than 3.17", logo, v => { logo = v; Draw(); }),
                logo ? Lines("Log out of Speediance, so the login screen shows. Have your password ready.", "Tap the Speediance logo 5 times.", "Tap APP Version 6 times.", "Tap Setting. Do not tap Factory Reset.", "Open About phone (or About tablet) and tap Build number 7 times.")
                     : Lines("Log out of Speediance, so the login screen shows. Have your password ready.", "Plug any USB keyboard into the Gym Monster. Press Windows + N, or Command + N on an Apple keyboard.", "Swipe down and tap the gear.", "Open About phone (or About tablet) and tap Build number 7 times."),
                Ui.Btn("Done, next step", () => { step = 2; Draw(); }, Kind.Primary)],
            2 => [Lines("In Settings, open System, then Developer options.", "Turn on USB debugging, if it is there.", "Turn on Wireless debugging. If it asks about your Wi-Fi, tick Always allow, then Allow.", "Click the words “Wireless debugging”, then “Pair device with pairing code”. Leave that box open."),
                byHand ? Ui.Row(12, Ui.Labeled("Address", Field("setup-host", "192.168.1.50")).Grow(), Ui.Labeled("Port in the code box", Field("setup-pair", "37123")).Grow(), Ui.Labeled("Port on the page behind it", Field("setup-connect", "41234")).Grow())
                    : Codes.Count == 0 ? Ui.Text("Looking for a Gym Monster that shows a code. This PC has to be on the same network. If Windows asks about adb, allow it on private networks.", color: "Amber")
                    : Codes.Count == 1 ? Ui.Text($"Found {Codes[0]}. Check that this is the address in the box.", color: "Green")
                    : Ui.Choice("Which one is the Gym Monster?", Codes.Select(h => (h, h)), Target(), h => { pick = h; Draw(); }),
                Ui.Row(8, Field("setup-code", "6-digit code", enter: PairMachine).Wide(170), Btn("Pair", PairMachine, () => !MachineCare.Busy && Val("setup-code").Count(char.IsAsciiDigit) == 6),
                    Ui.Btn(byHand ? "Find it for me" : "Enter the address by hand", () => { byHand = !byHand; Draw(); }),
                    MachineLink.Local(hub["helper/config"]["host"].Text) ? Ui.Btn("Already paired? Connect", () => Work("Connecting…", () => Reach(hub["helper/config"]["host"].Text)), on: free) : null)],
            3 when machine is { } m => [Ui.Strong($"{m.Name}, {m.Host}"),
                Ui.Text((m.HasHelper ? "Open GM Helper is already there and will be updated. Its data stays. " : $"This puts Open GM Helper {MachineCare.Packed} on the Gym Monster and turns on screen control. ")
                    + "It also lets the helper open Wireless debugging for a moment by itself, to bring touch control back after a restart."),
                m.HasHelper && hub["helper/config"]["host"].Text != m.Host ? Ui.Text("This gives it a new pairing code. Phones and computers paired earlier need the new one.", color: "Amber") : null,
                Ui.Btn(m.HasHelper ? "Update the helper" : "Install the helper", () => InstallHelper(m), Kind.Primary, on: free)],
            4 => [Tick("The helper answers", reading != null), Tick(reading?.Screen == true ? "Screen control is on" : "In Open GM Helper on the machine, tap 1. Turn on screen control", reading?.Screen == true),
                Tick(reading?.Bluetooth == true ? "Bluetooth is on" : "Tap 2. Allow Bluetooth and audio", reading?.Bluetooth == true), Tick(reading?.Touch == true ? "Touch control is on" : "Touch control is starting", reading?.Touch == true),
                Tick(reading?.SelfCare == true ? "It can bring touch control back after a restart" : "Preparing it for restarts. This takes up to a minute", reading?.SelfCare == true),
                Ui.Dim("Then tap 4. Back to Speediance and sign in. The machine may go dark or restart, and can show the Speediance logo for several minutes. Leave it on."),
                Ui.Btn("I'm back in Speediance", () => { setup = false; step = 1; machine = null; Draw(); }, Kind.Primary)],
            _ => [Ui.Dim("Pair with the Gym Monster first."), Ui.Btn("Go to pairing", () => { step = 2; Draw(); })],
        };
        return Ui.Card($"Set up a Gym Monster. Step {step} of 4: {steps[step - 1]}", "Do this once, standing at the machine. Keep the weight off and the handles free.",
            [.. now, did.Length > 0 ? Ui.Strong(did) : null,
             Ui.Row(8, step > 1 ? Ui.Btn("Back", () => { step--; Draw(); }, small: true, on: free) : null, Ui.Btn("Close setup", () => { setup = false; Clear("setup-code"); Draw(); }, small: true, on: free))]);
    }
    private static UIElement Tick(string text, bool on) => Ui.Text((on ? "✓  " : "○  ") + text, color: on ? "Green" : "Text");

    /// Shown once the machine is set up: updating, touch control and scanning.
    private UIElement? CareCard()
    {
        if (reading is not { } r || !state.Exists) return null;
        var free = !MachineCare.Busy; var old = r.OlderThan(MachineCare.Packed); var running = scan["state"].Text == "running";
        return Ui.Card("Look after it", null,
            Ui.Text($"Helper {r.Version}" + (old ? $". Version {MachineCare.Packed} is ready and installs by itself while the weight is off." : "")),
            old && r.CanOpen ? Ui.Btn("Update the helper now", UpdateHelper, on: free && r.SafeToUpdate) : old ? Ui.Text("This helper is too old to be updated from here. Set it up again once.", color: "Amber") : null,
            !r.Screen ? Ui.Text("Turn on screen control in Open GM Helper on the machine.", color: "Amber")
                : r.Touch ? Ui.Text(r.SelfCare ? "Touch control is on, and comes back by itself after a restart." : "Touch control is on.", color: "Green")
                : Ui.Col(8, Ui.Text("Touch control is off. " + (r.SelfCare ? "The helper brings it back by itself within a few minutes." : "It stops when the machine restarts."), color: "Amber"), Ui.Btn("Start touch control now", StartTouch, Kind.Primary, on: free && (r.CanOpen || r.SelfCare))),
            did.Length > 0 || MachineCare.Status.Length > 0 ? Ui.Strong(did.Length > 0 ? did : MachineCare.Status) : null,
            running ? Ui.Row(8, Ui.Text($"Scanning: {scan["step"].Text} ({scan["done"].Int} of {scan["total"].Int})").Mid(), Ui.Btn("Stop the scan", () => Run(async () => scan = await hub.Api("helper/scan", "DELETE")), Kind.Danger))
                : Ui.Col(8, Ui.Dim(scan["needs_scan"].Bool ? "Speediance has changed. Scan its screens, so the controls are found." : "If a control is not found after a Speediance update, scan its screens."),
                    Ui.Row(8, Ui.Btn("Scan my language", () => Scan(false), scan["needs_scan"].Bool ? Kind.Primary : Kind.Plain, on: free && r.Touch), Ui.Btn("Scan every language", () => Scan(true), on: free && r.Touch))),
            Ui.Btn("Set up a Gym Monster again", () => { setup = true; step = 1; Draw(); }, small: true));
    }
}
