using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;

namespace OpenGM;

/// Lets phones find this PC and asks before one connects.
static class PhoneCare
{
    private static readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(2) };
    private static readonly HashSet<string> done = [];
    private static readonly Dictionary<string, string> wrong = [];
    private static PhoneBeacon? beacon; private static string said = ""; private static bool looking, deciding; private static int turn;
    /// Cards for the phones that are waiting. The window shows them above every page.
    public static readonly StackPanel Panel = new();
    private static List<PhoneRequest> waiting = [];

    public static void Start() { timer.Tick += async (_, _) => await Look(); timer.Start(); Theme.Changed += Draw; }
    public static void Stop() { timer.Stop(); beacon?.Dispose(); beacon = null; }

    private static async Task Look()
    {
        if (looking || deciding) return;
        looking = true;
        try
        {
            if (turn++ % 5 == 0) await Announce();
            var all = PhoneRequest.Read(await Hub.Shared.Api("nearby-pairing/pending"));
            done.IntersectWith(all.Select(r => r.Id));
            var now = all.Where(r => !done.Contains(r.Id)).ToList();
            if (deciding || now.SequenceEqual(waiting)) return;   // keep what is being typed
            waiting = now; Draw();
        }
        catch (HubError) { }   // the server is starting or stopping
        finally { looking = false; }
    }

    /// Says where this PC is, and again when the network changes.
    private static async Task Announce()
    {
        J at; try { at = await Hub.Shared.Api("nearby-pairing/transport"); } catch (HubError) { beacon?.Dispose(); beacon = null; said = ""; return; }
        var addresses = PhoneBeacon.Addresses(); var now = $"{at["port"].Int} {at["pin"].Text} {string.Join(' ', addresses)}";
        if (now == said && beacon != null) return;
        beacon?.Dispose(); beacon = null; said = now;
        if (addresses.Count == 0) return;
        var next = new PhoneBeacon(Environment.MachineName, at["port"].Int, at["pin"].Text, addresses);
        if (!next.Working) { next.Dispose(); return; }
        beacon = next; next.Start();
    }

    private static void Draw()
    {
        var typed = Ui.Inside<TextBox>(Panel).Where(b => b.DataContext is string).ToDictionary(b => (string)b.DataContext, b => b.Text);
        Panel.Children.Clear();
        foreach (var r in waiting)
        {
            var code = new TextBox { Tag = "Code from phone", DataContext = r.Id, Text = typed.GetValueOrDefault(r.Id, "") }.Name("Code shown on " + r.Name).Wide(190);
            var allow = Ui.Btn("Allow", () => Decide(r, true, code.Text), Kind.Primary); allow.IsEnabled = !deciding && PhoneRequest.Code(code.Text) != null;
            code.TextChanged += (_, _) => allow.IsEnabled = !deciding && PhoneRequest.Code(code.Text) != null;
            code.KeyDown += (_, e) => { if (e.Key == Key.Enter && allow.IsEnabled) { e.Handled = true; Decide(r, true, code.Text); } };
            var card = Ui.Card("Connect " + r.Name, null,
                Ui.Text($"{r.Address} wants to use your training pages and Gym Monster. Enter the eight characters shown on this phone."),
                Ui.Row(8, code, Ui.Btn("Deny", () => Decide(r, false, ""), on: !deciding), allow),
                wrong.TryGetValue(r.Id, out var why) ? Ui.Text(why, color: "Amber") : null);
            card.Margin = new(28, 16, 28, 0); card.MaxWidth = 1120; Panel.Children.Add(card);
        }
    }

    private static async void Decide(PhoneRequest r, bool allow, string typed)
    {
        if (deciding) return;
        deciding = true; wrong.Remove(r.Id); Draw();
        try
        {
            var machine = allow && (await Hub.Shared.Api("helper/config")) is var c && c["host"].Text.Length > 0 && c["token"].Text.Length > 0;
            var got = (await Hub.Shared.Api("nearby-pairing/decide", "POST", r.Decision(allow, typed, machine)))["state"].Text;
            if (got != (allow ? "approved" : "denied")) throw new HubError("That request ran out. Start pairing again on the phone.");
            done.Add(r.Id); waiting = waiting.Where(x => x.Id != r.Id).ToList();
            if (allow) Hub.Shared.Say($"{r.Name} is connected.");
        }
        catch (HubError e) { wrong[r.Id] = e.Message; }
        finally { deciding = false; Draw(); }
    }
}
