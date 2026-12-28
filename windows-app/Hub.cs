using System.Text.Json;
using System.Windows;
using System.Windows.Threading;

namespace OpenGM;

/// Reads and changes what GM Hub shows, through the server that runs on this PC.
sealed class Hub
{
    public static readonly Hub Shared = new();
    private readonly ManagerClient client = new(Server.Address);
    private int generation;
    public event Action? SessionChanged;
    private string Revision => this["account"]["session_revision"].Text;
    private readonly Dictionary<string, J> answers = [];
    private bool queued;

    /// Something the pages show has changed. Several changes in a row are announced once.
    public event Action? Changed;
    public event Action? Chrome;   // the message, the question or the busy mark
    public Draft? Draft;   // the workout open in the builder
    public bool SavingWorkout;
    public string Saved = "";
    public string SyncNote = "";
    public bool Syncing;
    private bool synced;
    public int Working;
    public (string Text, bool Bad) Notice;
    public Question? Asked;
    public Dictionary<string, string> Library = [];   // exercise name to its Speediance number
    private readonly DispatcherTimer noticeTimer = new();

    public sealed record Question(string Title, string Button, Func<string, Task> Action, bool Danger, string? Field);

    private Hub() { noticeTimer.Tick += (_, _) => { noticeTimer.Stop(); Notice = default; Chrome?.Invoke(); }; }

    public J this[string path] => answers.GetValueOrDefault(path);
    public bool Loaded(string path) => answers.ContainsKey(path);
    public bool Connected => this["account"]["connected"].Bool;
    public bool Lbs => this["account"]["unit"].Text == "lbs";

    public void Touch()
    {
        if (queued) return;
        queued = true;
        Application.Current.Dispatcher.BeginInvoke(DispatcherPriority.DataBind, () => { queued = false; Changed?.Invoke(); });
    }

    public async Task<J> Api(string path, string method = "GET", object? body = null)
    {
        if (method != "GET" && !Loaded("account")) await RefreshAccount();
        var current = generation;
        try
        {
            var result = await client.Api(path, method, body, Revision);
            if (generation != current) throw new HubError("The Speediance session changed. Please try again.");
            return result;
        }
        catch (HubError e) when (e.Code == 409 && method != "GET")
        {
            await RefreshAccount();
            throw;
        }
    }

    /// Check the browser's sign-in before showing or changing private data.
    public async Task<bool> RefreshAccount()
    {
        var account = await Api("account");
        if (!account["connected"].Exists || account["unit"].Text is not ("kg" or "lbs"))
            throw new HubError("Open Manager did not return account settings. Restart Open GM.");
        bool hadAccount = Loaded("account");
        bool changed = hadAccount && (Revision != account["session_revision"].Text ||
            Connected != account["connected"].Bool || this["account"]["unit"].Text != account["unit"].Text);
        if (changed)
        {
            bool unsaved = Draft != null && Draft.Print != Saved;
            generation++;
            answers.Clear(); Library.Clear(); Draft = null; Saved = ""; synced = false; Asked = null;
            Hush();
            if (unsaved) Say("The Speediance session changed. The open draft was closed to keep it separate from the new session.", true);
        }
        answers["account"] = account;
        if (changed) SessionChanged?.Invoke();
        if (!hadAccount || changed) Touch();
        return changed;
    }

    public async Task Load(params string[] paths)
    {
        if (paths.Contains("account")) await RefreshAccount();
        var current = generation;
        var keys = paths.Where(p => p != "account").ToArray();
        var got = await Task.WhenAll(keys.Select(p => Api(p)));
        if (current != generation) return;
        for (var i = 0; i < keys.Length; i++) answers[keys[i]] = got[i];
        Touch();
    }

    /// Copies finished sessions from Speediance. Runs by itself once each time the app is opened.
    public async Task SyncHistory(bool again, Func<Task> reload)
    {
        if (Syncing || (!again && synced)) return;
        Syncing = true; Touch();
        int read = 0, left = 0, current = generation;
        try
        {
            do
            {
                var r = await Api("history/sync", "POST");
                var remaining = r["remaining"].Int;
                if (!r["read"].Exists || !r["remaining"].Exists || remaining < 0 || (left > 0 && remaining >= left))
                    throw new HubError("History sync paused because no progress was reported. Try syncing again later.");
                read += r["read"].Int; left = remaining;
                SyncNote = left > 0 ? $"Copying your sessions: {read} done, {left} to go." : ""; Touch();
            } while (left > 0);
            await reload();
            if (current != generation) return;
            synced = true;
        }
        finally { Syncing = false; SyncNote = ""; Touch(); }
        if (again) Say(read > 0 ? $"{Ui.Many(read, "session")} copied." : "Your history is up to date.");
    }

    /// Runs an action and shows what went wrong if it fails.
    public async void Run(Func<Task> action) => await Attempt(action);
    public async Task<bool> Attempt(Func<Task> action)
    {
        Working++; Chrome?.Invoke();
        try { await action(); return true; }
        catch (HubError e) { Say(e.Message, true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidOperationException or JsonException) { Say(e.Message, true); }
        finally { Working--; Chrome?.Invoke(); Touch(); }
        return false;
    }

    public void Say(string text, bool bad = false)
    {
        Notice = (text, bad); noticeTimer.Stop(); noticeTimer.Interval = TimeSpan.FromSeconds(bad ? 12 : 5); noticeTimer.Start(); Chrome?.Invoke();
    }
    public void Hush() { Notice = default; noticeTimer.Stop(); Chrome?.Invoke(); }

    public void Ask(string title, string button, Func<Task> action, bool danger = true) { Asked = new(title, button, _ => action(), danger, null); Chrome?.Invoke(); }
    public void AskText(string title, string hint, string button, Func<string, Task> action) { Asked = new(title, button, action, false, hint); Chrome?.Invoke(); }
    public void Answer(bool yes, string text = "")
    {
        if (Asked is not { } q) return;
        Asked = null; Chrome?.Invoke();
        if (yes) Run(() => q.Action(text));
    }

    public async Task LoadLibrary()
    {
        if (Library.Count > 0) return;
        foreach (var group in (await Api("library?limit=2000&hidden=1"))["exercises"].List.GroupBy(e => e["name"].Text))
            foreach (var e in group)
            {
                var id = e["exercise_id"].Text;
                Library[group.Count() > 1 ? $"{group.Key} ({id})" : group.Key] = id;
            }
        Touch();
    }
    public string ExerciseId(string name) => Library.TryGetValue(name, out var id) ? id : throw new HubError("Pick an exercise from the list.");

    public static string Esc(string s) => Uri.EscapeDataString(s);
    public static void OpenWeb(string page) => Shared.Run(async () => Open(await Server.Address() + page));
    public static void Open(string address)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(address) { UseShellExecute = true })?.Dispose(); }
        catch (System.ComponentModel.Win32Exception) { Shared.Say("Windows has no app that opens this.", true); }
    }
    public static void Copy(string s)
    {
        try { Clipboard.SetText(s); Shared.Say("Copied."); } catch (System.Runtime.InteropServices.ExternalException) { Shared.Say("Another app is using the clipboard. Try again.", true); }
    }

    /// Asks where to save, then saves. The bytes are made only after a place was picked.
    public void SaveAs(string name, Func<Task<byte[]>> make)
    {
        foreach (var c in Path.GetInvalidFileNameChars()) name = name.Replace(c, '-');
        var ext = Path.GetExtension(name);
        var box = new Microsoft.Win32.SaveFileDialog { FileName = name, DefaultExt = ext, Filter = $"{ext.TrimStart('.').ToUpperInvariant()} file|*{ext}" };
        if (box.ShowDialog() != true) return;
        Run(async () => { await File.WriteAllBytesAsync(box.FileName, await make()); Say($"Saved {Path.GetFileName(box.FileName)}."); });
    }
    public async Task<byte[]> Download(string path)
    {
        var current = generation;
        var data = await client.Download(path);
        if (current != generation) throw new HubError("The Speediance session changed. Export again from the current account.");
        return data;
    }
}
