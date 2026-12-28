using System.Diagnostics;
using System.Text;

namespace OpenGM;

/// Starts the bundled manager. The child announces its bound port over a
/// private pipe. An unrelated process on port 5001 never receives a request.
static class Server
{
    private static readonly string? configured = Environment.GetEnvironmentVariable("OPENGM_MANAGER_URL");
#if SELFTEST
    private static string? given => FixtureSignedIn.HasValue ? null : configured;
#else
    private static string? given => configured;
#endif
    private static Process? running;
    private static Task<string>? starting;
    private static readonly object gate = new();
#if SELFTEST
    internal static bool? FixtureSignedIn;
#endif

    public static string Web { get; private set; } = "";
    public static string LogFile => Path.Combine(Prefs.Folder, "server.log");
    public static bool Running => Web.Length > 0 && (!string.IsNullOrEmpty(given) || running is { HasExited: false });

    // Every request waits for the same startup, even when several pages load at once.
    public static Task<string> Address()
    {
        lock (gate)
        {
            if (Running) return Task.FromResult(Web);
            if (starting is { IsCompleted: false }) return starting;
            if (!string.IsNullOrEmpty(given))
            {
                if (!Uri.TryCreate(given, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttp ||
                    !uri.IsLoopback || uri.UserInfo != "" || uri.PathAndQuery != "/" || uri.Fragment != "" || uri.Port < 1)
                    throw new HubError("OPENGM_MANAGER_URL must be a local HTTP address with a port.");
                Web = uri.GetLeftPart(UriPartial.Authority);
                return Task.FromResult(Web);
            }
            return starting = Start();
        }
    }

    private static async Task<string> Start()
    {
        string here = AppContext.BaseDirectory, python = Path.Combine(here, "python", "python.exe"), code = Path.Combine(here, "OpenManager");
        var script = Path.Combine(code, "tools", "desktop_manager.py");
#if SELFTEST
        if (FixtureSignedIn.HasValue) script = Path.Combine(code, "tools", "fixture.py");
#endif
        if (!File.Exists(python) || !File.Exists(script) || !File.Exists(Path.Combine(code, "app.py")))
            throw new HubError("Part of Open GM is missing. Unpack the whole download into one folder, then open it again.");
        Directory.CreateDirectory(Prefs.Folder);
        var info = new ProcessStartInfo(python)
        {
            WorkingDirectory = code, CreateNoWindow = true, UseShellExecute = false,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        foreach (var a in new[] { "-I", "-B", "-u", "-X", "utf8", script }) info.ArgumentList.Add(a);
#if SELFTEST
        if (FixtureSignedIn == true) info.ArgumentList.Add("--signed-in");
#else
        // The primary listener stays on loopback. Only the pinned phone
        // listener is exposed to Wi-Fi. Fixture builds never open a LAN socket.
        info.ArgumentList.Add("--nearby");
#endif
        info.Environment["OPENGM_DATA_DIR"] = Prefs.Folder;
        DesktopEnvironment.Prepare(info.Environment,
#if SELFTEST
            Prefs.Folder
#else
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
#endif
        );
        running?.Dispose();
        var p = new Process { StartInfo = info };
        Web = "";
        running = null;
        // Close each diagnostic write. A crashed server cannot keep its log locked.
        File.WriteAllText(LogFile, "");
        p.ErrorDataReceived += (_, e) =>
        {
            if (e.Data == null) return;
            lock (gate)
            {
                if (running != p) return;
                try { File.AppendAllText(LogFile, e.Data + Environment.NewLine); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
            }
        };
        try
        {
            p.Start();
            running = p;
            p.BeginErrorReadLine();
            var line = await p.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(30));
            if (line == null || !line.StartsWith("OPENGM_READY ", StringComparison.Ordinal) ||
                !ushort.TryParse(line.AsSpan(13), out var port) || port == 0 || p.HasExited || p != running)
                throw new HubError("Open GM's server could not start. Check the server log in Settings, then try again.");
            return Web = $"http://127.0.0.1:{port}";
        }
        catch (Exception error)
        {
            if (running == p) Stop(); else p.Dispose();
            if (error is HubError) throw;
            throw new HubError("Open GM's server could not start. Check the server log in Settings, then try again.");
        }
    }

    public static void Stop()
    {
        lock (gate)
        {
            Web = "";
            var p = running;
            running = null;
            if (p == null) return;
            // Python watches this pipe. Windows closes it even if Open GM crashes.
            try { p.StandardInput.Close(); if (!p.WaitForExit(1000)) p.Kill(true); }
            catch (Exception error) when (error is InvalidOperationException or IOException or System.ComponentModel.Win32Exception) { }
            finally { p.Dispose(); }
        }
    }
}
