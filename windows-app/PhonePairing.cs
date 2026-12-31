using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace OpenGM;

/// A phone that asked to connect and shows a code to compare.
sealed record PhoneRequest(string Id, string Name, string Address)
{
    /// Phones over Wi-Fi always show a code. A request without one is never offered.
    public static List<PhoneRequest> Read(J answer) => answer["requests"].List
        .Where(r => r["requires_code"].Bool && r["id"].Text.Length > 0)
        .Select(r => new PhoneRequest(r["id"].Text, r["name"].Text, r["address"].Text)).ToList();

    public static string? Code(string typed)
    {
        var s = typed.Replace(" ", "").Replace("-", "").ToUpperInvariant();
        return s.Length == 8 && s.All(char.IsAsciiHexDigit) ? s : null;
    }

    /// The server adds the saved Gym Monster itself, so its pairing code never passes through the window.
    public Dictionary<string, object> Decision(bool allow, string typed, bool machine)
    {
        var body = new Dictionary<string, object> { ["id"] = Id, ["allow"] = allow };
        if (!allow) return body;
        body["verification_code"] = Code(typed) ?? throw new HubError("Enter the eight characters shown on the phone.");
        if (!machine) body["manager_only"] = true;
        return body;
    }
}

/// Tells phones on the same Wi-Fi where this PC's secure phone listener is (multicast DNS, _opengm._tcp).
/// It says a name, an address, a port and the certificate's fingerprint. It never carries a code or a token.
sealed class PhoneBeacon : IDisposable
{
    private const string Service = "_opengm._tcp.local";
    private static readonly IPAddress Group = IPAddress.Parse("224.0.0.251");
    private readonly string name, instance, host;
    private readonly int port;
    private readonly string pin;
    private readonly List<(IPAddress Address, UdpClient Socket)> links = [];
    private readonly CancellationTokenSource stop = new();

    public PhoneBeacon(string computer, int port, string pin, IEnumerable<IPAddress> addresses)
    {
        if (port is < 1 or > 65535 || pin.Length != 64 || !pin.All(char.IsAsciiHexDigit)) throw new HubError("Phone pairing is unavailable. Restart Open GM.");
        this.port = port; this.pin = pin; name = Short(computer.Length == 0 ? "PC" : computer, 50);
        instance = "OpenGM-" + name.Replace('.', '-'); host = "opengm-" + pin[..12].ToLowerInvariant();
        foreach (var address in addresses)
        {
            var u = new UdpClient(AddressFamily.InterNetwork);
            try
            {
                // Windows itself listens on this port too, so it has to be shared.
                u.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                u.Client.Bind(new IPEndPoint(IPAddress.Any, 5353));
                u.JoinMulticastGroup(Group, address);
                u.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, address.GetAddressBytes());
                u.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 255);
                links.Add((address, u));
            }
            catch (SocketException) { u.Dispose(); }
        }
    }

    public bool Working => links.Count > 0;

    /// Home and office addresses of this PC, the ones a phone can reach.
    public static List<IPAddress> Addresses() => NetworkInterface.GetAllNetworkInterfaces()
        .Where(n => n.OperationalStatus == OperationalStatus.Up && n.SupportsMulticast && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
        .SelectMany(n => n.GetIPProperties().UnicastAddresses).Select(a => a.Address)
        .Where(Local).Distinct().OrderBy(a => a.ToString(), StringComparer.Ordinal).ToList();
    public static bool Local(IPAddress a)
    {
        var b = a.GetAddressBytes();
        return b.Length == 4 && (b[0] == 10 || b[0] == 172 && b[1] is >= 16 and <= 31 || b[0] == 192 && b[1] == 168);
    }

    public void Start()
    {
        foreach (var link in links) _ = Answer(link.Address, link.Socket);
        _ = Announce();
    }

    private async Task Announce()
    {
        try { for (var i = 0; i < 3 && !stop.IsCancellationRequested; i++) { Send(120); await Task.Delay(1000, stop.Token); } }
        catch (OperationCanceledException) { }
    }

    private async Task Answer(IPAddress address, UdpClient socket)
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                var got = await socket.ReceiveAsync(stop.Token);
                if (Asks(got.Buffer)) await socket.SendAsync(Reply(address, 120), new IPEndPoint(Group, 5353), stop.Token);
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { return; }
            catch (SocketException) { try { await Task.Delay(1000, stop.Token); } catch (OperationCanceledException) { return; } }
        }
    }

    private void Send(uint life)
    {
        foreach (var (address, socket) in links)
            try { socket.Send(Reply(address, life), new IPEndPoint(Group, 5353)); } catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
    }

    /// True when a packet is a question about this service, this PC or its address. Anything malformed is ignored.
    public bool Asks(byte[] p)
    {
        if (p.Length < 12 || (p[2] & 0xF8) != 0) return false;   // answers and other kinds of message
        int count = p[4] << 8 | p[5], at = 12;
        for (var i = 0; i < count && i < 64; i++)
        {
            if (Name(p, ref at) is not { } asked || at + 4 > p.Length) return false;
            at += 4;
            if (asked.Equals(Service, StringComparison.OrdinalIgnoreCase) || asked.Equals($"{instance}.{Service}", StringComparison.OrdinalIgnoreCase)
                || asked.Equals(host + ".local", StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    private static string? Name(byte[] p, ref int at)
    {
        var parts = new List<string>(); int here = at, jumps = 0; var jumped = false;
        while (here < p.Length)
        {
            int n = p[here];
            if (n == 0) { if (!jumped) at = here + 1; return string.Join('.', parts); }
            if ((n & 0xC0) == 0xC0)
            {
                if (here + 1 >= p.Length || ++jumps > 16) return null;
                if (!jumped) at = here + 2;
                jumped = true; here = (n & 0x3F) << 8 | p[here + 1]; continue;
            }
            if (n > 63 || here + 1 + n > p.Length || parts.Count > 32) return null;
            parts.Add(Encoding.UTF8.GetString(p, here + 1, n)); here += 1 + n;
        }
        return null;
    }

    public byte[] Reply(IPAddress address, uint life)
    {
        var o = new List<byte> { 0, 0, 0x84, 0, 0, 0, 0, 4, 0, 0, 0, 0 };
        void Two(int v) { o.Add((byte)(v >> 8)); o.Add((byte)v); }
        byte[] Label(string s) { var b = Encoding.UTF8.GetBytes(s); return [(byte)b.Length, .. b]; }
        byte[] kind = [.. Label("_opengm"), .. Label("_tcp"), .. Label("local"), 0], me = [.. Label(instance), .. kind], pc = [.. Label(host), .. Label("local"), 0];
        void Record(byte[] owner, int type, bool only, byte[] data)
        {
            o.AddRange(owner); Two(type); Two(only ? 0x8001 : 1); Two((int)(life >> 16)); Two((int)(life & 0xFFFF)); Two(data.Length); o.AddRange(data);
        }
        Record(kind, 12, false, me);
        Record(me, 33, true, [0, 0, 0, 0, (byte)(port >> 8), (byte)port, .. pc]);
        Record(me, 16, true, [.. Label("name=" + name), .. Label("manager_port=" + port), .. Label("manager_pin=" + pin), .. Label("pairing=2"), .. Label("ipv4=" + address)]);
        Record(pc, 1, true, address.GetAddressBytes());
        return [.. o];
    }

    /// Cuts at a whole character, because a name on the network is limited in bytes.
    private static string Short(string s, int bytes)
    {
        var b = new StringBuilder(); var used = 0;
        foreach (var r in s.EnumerateRunes()) { if (Rune.IsControl(r)) continue; if ((used += r.Utf8SequenceLength) > bytes) break; b.Append(r); }
        return b.Length == 0 ? "PC" : b.ToString();
    }

    public void Dispose()
    {
        if (stop.IsCancellationRequested) return;
        Send(0);   // says goodbye, so phones stop offering this PC
        stop.Cancel(); foreach (var (_, socket) in links) socket.Dispose();
    }
}
