using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace OpenGM;

/// A page of the hub. It keeps what you typed and where you scrolled while its content is drawn again.
abstract class Section
{
    protected static Hub hub => Hub.Shared;
    private readonly Dictionary<string, TextBox> boxes = [];
    private readonly Dictionary<string, ScrollViewer> scrolls = [];
    private readonly List<Action> live = [];
    private readonly HashSet<string> ready = [];
    public Action<string> Open = _ => { };

    public abstract Task Load();
    public abstract FrameworkElement Build();
    public virtual bool Full => false;   // uses the whole window and scrolls its own parts
    public virtual void Shown(bool on) { }

    public FrameworkElement Make() { live.Clear(); var e = Build(); Wake(); return e; }
    protected void Wake() { foreach (var a in live.ToList()) a(); }
    protected void Live(Action a) => live.Add(a);
    protected static void Draw() => hub.Touch();
    protected Task Reload() => hub.Attempt(Load);
    protected static void Run(Func<Task> action) => hub.Run(action);

    private TextBox Raw(string key)
    {
        if (!boxes.TryGetValue(key, out var b)) { boxes[key] = b = new TextBox(); b.TextChanged += (_, _) => Wake(); }
        return b;
    }
    protected string Val(string key) => Raw(key).Text;
    protected void Set(string key, string text) => Raw(key).Text = text;
    protected void Clear(params string[] keys) { foreach (var k in keys) Set(k, ""); }
    protected TextBox Field(string key, string hint, bool tall = false, bool search = false, Action? enter = null)
    {
        var b = Raw(key); b.Tag = hint;
        if (!ready.Add(key)) return b;
        b.Name(hint);
        if (tall) { b.AcceptsReturn = true; b.TextWrapping = TextWrapping.Wrap; b.MinHeight = 64; b.VerticalContentAlignment = VerticalAlignment.Top; }
        if (search) b.TextChanged += (_, _) => Draw();
        if (enter != null) b.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; enter(); } };
        return b;
    }
    /// A button that can be pressed only while something is true, checked again with every letter typed.
    protected Button Btn(string text, Action act, Func<bool> when, Kind kind = Kind.Primary) { var b = Ui.Btn(text, act, kind); Live(() => b.IsEnabled = when()); return b; }
    protected ScrollViewer Scroll(string key, UIElement content, double height = double.NaN)
    {
        if (!scrolls.TryGetValue(key, out var s)) scrolls[key] = s = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        s.Height = height; s.Content = content; return Ui.Free(s);
    }
    protected bool Empty(string key) => string.IsNullOrWhiteSpace(Val(key));

    /// Finds a Speediance exercise while you type.
    protected Box ExerciseField(string key, string hint)
    {
        var list = Ui.Col(5); var box = Field(key, hint);
        Live(() =>
        {
            var name = box.Text; list.Children.Clear(); list.Visibility = Visibility.Collapsed;
            if (name.Length < 2 || hub.Library.ContainsKey(name)) return;
            list.Visibility = Visibility.Visible;
            var found = hub.Library.Keys.Where(n => n.Contains(name, StringComparison.CurrentCultureIgnoreCase)).OrderBy(n => n.Length).ThenBy(n => n).Take(6).ToList();
            foreach (var n in found) list.Children.Add(Ui.Btn(n, () => box.Text = n, small: true));
            if (found.Count == 0) list.Children.Add(Ui.Dim(hub.Library.Count == 0 ? "Sign in to Speediance to see its exercises." : "No exercise has that name."));
        });
        return Ui.Col(6, box, list);
    }

    protected static Box Page(string? title, params IEnumerable<UIElement?> kids)
    {
        var p = Ui.Col(16, [title == null ? null : Ui.Heading(title, 24), .. kids]); p.Margin = new(28, 22, 28, 28); p.MaxWidth = 1120; return p;
    }
}

/// The window: the list of pages on the left, the page on the right, and messages over it.
sealed class Shell : Window
{
    private static Hub hub => Hub.Shared;
    private (string Id, string Name, Section Page)[] pages = MakePages();
    private static (string Id, string Name, Section Page)[] MakePages() =>
    [
        ("today", "Today", new TodayPage()), ("calendar", "Calendar", new CalendarPage()), ("workouts", "Workouts", new WorkoutsPage()), ("progress", "Progress", new ProgressPage()), ("coach", "Coach", new CoachPage()),
        ("community", "Community", new CommunityPage()), ("exercises", "Notes", new NotesPage()), ("archive", "Archive", new ArchivePage()), ("food", "Food", new FoodPage()), ("machine", "Gym Monster", new MachinePage()), ("access", "Access", new AccessPage()),
        ("settings", "Settings", new SettingsPage()),
    ];
    private readonly Border side = new() { Width = 196 }, body = new(), message = new() { VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Center, Margin = new(24) };
    private readonly Grid ask = new() { Visibility = Visibility.Collapsed };
    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
    private readonly Border busy = new() { Height = 2, VerticalAlignment = VerticalAlignment.Top, Visibility = Visibility.Hidden };
    private readonly Dictionary<string, double> places = [];
    private string at = "";
    private Hub.Question? shown;

    public Shell()
    {
        Title = "Open GM"; Width = Math.Clamp(Prefs.Now.Width, 980, 4000); Height = Math.Clamp(Prefs.Now.Height, 600, 3000); MinWidth = 980; MinHeight = 600; WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = new("Segoe UI Variable Text, Segoe UI"); FontSize = 13; UseLayoutRounding = true; TextOptions.SetTextFormattingMode(this, TextFormattingMode.Ideal);
        AutomationProperties.SetLiveSetting(message, AutomationLiveSetting.Polite);
        foreach (var p in pages) p.Page.Open = Go;
        var main = new DockPanel(); DockPanel.SetDock(PhoneCare.Panel, Dock.Top); main.Children.Add(PhoneCare.Panel); main.Children.Add(body);
        var right = new Grid(); right.Children.Add(main); right.Children.Add(busy); right.Children.Add(message);
        var frame = new Grid(); frame.Children.Add(Ui.Row(0, side, right.Grow())); frame.Children.Add(ask); Content = frame;
        hub.Changed += Draw; hub.Chrome += Over; Theme.Changed += Paint;
        SourceInitialized += (_, _) => Theme.PaintTitleBar(this);
        hub.SessionChanged += () =>
        {
            Page.Shown(false);
            pages = MakePages();
            foreach (var p in pages) p.Page.Open = Go;
            places.Clear();
            scroll.ScrollToHome();
            Page.Shown(true);
            Draw();
        };
        Activated += (_, _) => { if (hub.Loaded("account")) Fetch(onlyIfChanged: true); };
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape && ask.Visibility == Visibility.Visible) { hub.Answer(false); e.Handled = true; } else if (e.Key == Key.F5) { Fetch(); e.Handled = true; } };
        Closing += (_, e) =>
        {
            if (hub.SavingWorkout) { e.Cancel = true; hub.Say("Wait for Speediance to confirm the save before closing Open GM.", true); return; }
            if (WorkoutsPage.Unsaved && !leaving) { e.Cancel = true; hub.Ask("Close Open GM without saving your workout?", "Close without saving", () => { leaving = true; Close(); return Task.CompletedTask; }); return; }
            if (WindowState == WindowState.Normal) (Prefs.Now.Width, Prefs.Now.Height) = (ActualWidth, ActualHeight);
            Prefs.Now.Save();
        };
        Paint(); Go(pages.Any(p => p.Id == Prefs.Now.Section) ? Prefs.Now.Section : "today");
    }
    private bool leaving;

    private Section Page => pages.First(p => p.Id == at).Page;
    private async void Fetch(bool onlyIfChanged = false)
    {
        if (onlyIfChanged)
        {
            // Preserve focused fields and selection on return from a browser
            // when nothing about the active session changed.
            try { if (await hub.RefreshAccount()) await hub.Attempt(Page.Load); }
            catch (HubError e) { hub.Say(e.Message, true); }
            return;
        }
        await hub.Attempt(async () =>
        {
            await hub.RefreshAccount();
            await Page.Load();
        });
    }

    public void Go(string id)
    {
        if (at == id) { Fetch(); return; }
        if (at.Length > 0) { places[at] = scroll.VerticalOffset; Page.Shown(false); }
        at = id; if (id != "settings") Prefs.Now.Section = id;
        hub.Hush(); Side(); Draw(); scroll.ScrollToVerticalOffset(places.GetValueOrDefault(id)); Page.Shown(true); Fetch();
    }

    private void Paint()
    {
        Background = Theme.Get("Detail"); Foreground = Theme.Get("Text"); side.Background = Theme.Get("Sidebar"); side.BorderBrush = Theme.Faint("Border", 0.6); side.BorderThickness = new(0, 0, 1, 0); busy.Background = Theme.Get("Accent");
        Theme.PaintTitleBar(this); Side(); if (at.Length > 0) Draw(); shown = null; Over();
    }

    private void Side()
    {
        Button Item(string id, string name)
        {
            var on = id == at; var bar = new Border { Width = 3, CornerRadius = new(1.5), Margin = new(0, 7, 0, 7), Background = on ? Theme.Get("Accent") : Brushes.Transparent };
            var b = Ui.Bare(Ui.Row(10, bar, Ui.Text(name, 13.5, on ? "Text" : "Muted", on ? FontWeights.SemiBold : FontWeights.Normal, false).Mid()), () => Go(id)).Name(name);
            b.HorizontalContentAlignment = HorizontalAlignment.Left; b.VerticalContentAlignment = VerticalAlignment.Stretch; b.Height = 36; b.Padding = new(3, 0, 8, 0); b.Background = on ? Theme.Get("Alt") : Brushes.Transparent;
            AutomationProperties.SetItemStatus(b, on ? "Selected" : ""); return b;
        }
        var brand = Ui.Row(10, new LoadStack(0.6, "Accent", 5, 20).Wide(26).Mid(), Ui.Heading("Open GM", 18).Mid()); brand.Margin = new(8, 8, 0, 16);
        var web = Ui.Btn("Open web version", () => Hub.OpenWeb("/gm-hub"), small: true).Tip("Opens the same hub in your browser."); web.HorizontalAlignment = HorizontalAlignment.Stretch;
        var bottom = Ui.Col(8, Item("settings", "Settings"), web); DockPanel.SetDock(bottom, Dock.Bottom); DockPanel.SetDock(brand, Dock.Top);
        var dock = new DockPanel { Margin = new(10, 10, 10, 14) }; dock.Children.Add(brand); dock.Children.Add(bottom);
        var list = Ui.Col(2, pages.Where(p => p.Id != "settings").Select(p => Item(p.Id, p.Name))); list.VerticalAlignment = VerticalAlignment.Top;
        dock.Children.Add(new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false, Content = list });
        Keep(() => side.Child = dock);
    }

    /// Changes part of the window without losing the place of the keyboard.
    private void Keep(Action change)
    {
        var had = Keyboard.FocusedElement as FrameworkElement; var inside = had != null && had.IsDescendantOf(this) && had != this; var name = had == null ? "" : AutomationProperties.GetName(had);
        change();
        if (!inside || ask.Visibility == Visibility.Visible) return;
        UpdateLayout();
        var next = had!.IsVisible && had.IsDescendantOf(this) ? had : name.Length == 0 ? null : Ui.Inside<Control>(this).FirstOrDefault(c => c.Focusable && c.IsEnabled && c.IsVisible && c.GetType() == had.GetType() && AutomationProperties.GetName(c) == name);
        next?.Focus();
    }

    private void Draw() => Keep(() =>
    {
        var page = Page; var made = page.Make();
        if (page.Full) { scroll.Content = null; body.Child = made; } else { scroll.Content = made; if (body.Child != scroll) body.Child = scroll; }
    });

    private void Over()
    {
        busy.Visibility = hub.Working > 0 ? Visibility.Visible : Visibility.Hidden;
        var (text, bad) = hub.Notice; message.Child = null;
        if (!string.IsNullOrEmpty(text))
        {
            var line = Ui.Text(text, 13, bad ? "Amber" : "Green", FontWeights.Medium).Most(560).Mid();
            message.Child = new Border { Background = Theme.Get("Alt"), BorderBrush = Theme.Get("Border"), BorderThickness = new(1), CornerRadius = new(10), Padding = new(16, 11, 10, 11), Child = Ui.Row(12, Ui.Icon(bad ? Ui.Warn : Ui.Tick, 14, bad ? "Amber" : "Green"), line, bad && text.Contains("Speediance") && text.Contains("sign", StringComparison.OrdinalIgnoreCase) ? Ui.SignIn() : null, Ui.IconBtn(Ui.Cross, "Close message", hub.Hush, color: "Muted", plain: true)) };
            message.Name(text); UIElementAutomationPeer.CreatePeerForElement(line)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        }
        if (hub.Asked == shown) return;
        shown = hub.Asked; ask.Children.Clear(); ask.Visibility = shown == null ? Visibility.Collapsed : Visibility.Visible;
        if (shown is not { } q) return;
        var shade = new Border { Background = Brushes.Black, Opacity = 0.55 }; shade.MouseLeftButtonDown += (_, _) => hub.Answer(false);
        var field = q.Field == null ? null : new TextBox { Tag = q.Field }.Name(q.Field);
        var yes = Ui.Btn(q.Button, () => hub.Answer(true, field?.Text ?? ""), q.Danger ? Kind.Danger : Kind.Primary); var no = Ui.Btn("Cancel", () => hub.Answer(false));
        if (field != null) field.KeyDown += (_, e) => { if (e.Key == Key.Enter) hub.Answer(true, field.Text); };
        var card = Ui.Card(null, null, Ui.Heading(q.Title, 16), field, Ui.Row(8, Ui.Space(), no, yes)); card.Width = 420; card.HorizontalAlignment = HorizontalAlignment.Center; card.VerticalAlignment = VerticalAlignment.Center;
        KeyboardNavigation.SetTabNavigation(card, KeyboardNavigationMode.Cycle); ask.Children.Add(shade); ask.Children.Add(card); UpdateLayout(); (field ?? (Control)no).Focus();
    }
}
