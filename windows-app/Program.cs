using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows;
using Microsoft.Win32;

namespace OpenGM;

static class Program
{
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(nint window);
    [DllImport("user32.dll")] private static extern bool ShowWindow(nint window, int how);

    [STAThread]
    private static int Main(string[] args)
    {
#if SELFTEST
        if (args.Length > 1 && args[0] == "--selftest") return SelfTest.Run(args[1], args.Contains("--signed-in"));
#endif
        using var one = new Mutex(true, @"Local\OpenGM", out var first);
        if (!first)
        {
            foreach (var p in Process.GetProcessesByName("OpenGM")) if (p.MainWindowHandle != 0) { ShowWindow(p.MainWindowHandle, 9); SetForegroundWindow(p.MainWindowHandle); }
            return 0;
        }
        var app = Start();
        app.DispatcherUnhandledException += (_, e) => { e.Handled = true; Note(e.Exception); Hub.Shared.Say("Something went wrong. Try that again.", true); };
        app.Exit += (_, _) => { MachineCare.Stop(); PhoneCare.Stop(); Server.Stop(); };
        var shell = new Shell(); app.MainWindow = shell; shell.Show(); MachineCare.Start(); PhoneCare.Start();
        return app.Run();
    }

    public static Application Start()
    {
        var app = new Application { ShutdownMode = ShutdownMode.OnMainWindowClose };
        // The first page loads before the message loop runs, and must still come back to this thread.
        SynchronizationContext.SetSynchronizationContext(new System.Windows.Threading.DispatcherSynchronizationContext(app.Dispatcher));
        app.Resources.MergedDictionaries.Add((ResourceDictionary)Application.LoadComponent(new Uri("/OpenGM;component/Theme.xaml", UriKind.Relative)));
        Theme.Apply();
        SystemEvents.UserPreferenceChanged += (_, e) => { if (e.Category == UserPreferenceCategory.General && Prefs.Now.Appearance == "system") app.Dispatcher.BeginInvoke(Theme.Apply); };
        return app;
    }

    private static void Note(Exception e) { try { File.AppendAllText(Path.Combine(Prefs.Folder, "app.log"), $"{DateTime.Now:s} {e}\n"); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } }
}
