using System.Globalization;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace OpenGM;

/// A value from the server's answers. Missing pieces read as empty, never crash.
readonly struct J(JsonNode? node)
{
    public JsonNode? Node { get; } = node;
    public J this[string key] => new((Node as JsonObject)?[key]);
    public J this[int i] => new(Node is JsonArray a && i >= 0 && i < a.Count ? a[i] : null);
    public bool Exists => Node != null;
    public string Text => Node is not JsonValue v ? "" : v.TryGetValue<string>(out var s) ? s : v.GetValueKind() == JsonValueKind.Number ? v.ToJsonString() : "";
    public double Number => Node is JsonValue v && v.GetValueKind() == JsonValueKind.Number && double.TryParse(v.ToJsonString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var d) && double.IsFinite(d) ? d : 0;
    public long Long => long.TryParse(Text, NumberStyles.Integer, CultureInfo.InvariantCulture, out var value) ? value : 0;
    public int Int => int.TryParse(Text, NumberStyles.Integer, CultureInfo.InvariantCulture, out var i) ? i : (int)Number;
    public bool Bool => Node?.GetValueKind() == JsonValueKind.True || Number != 0;
    public List<J> List => Node is JsonArray a ? a.Select(x => new J(x)).ToList() : [];
    public List<string> Texts => List.Select(x => x.Text).ToList();
    public Dictionary<string, J> Dict => Node is JsonObject o ? o.ToDictionary(p => p.Key, p => new J(p.Value)) : [];
    /// A whole number with separators, as "1,240".
    public string Count => Number.ToString("N0");
    /// A number without needless decimals, as "42.5" or "40".
    public string Short => Number.ToString("#,0.#");
    /// "2026-12-26T01:07" as "Dec 26".
    public string Day => Date(Text)?.ToString("MMM d") ?? Text;

    public static DateTime? Date(string s) => s.Length >= 10 && DateTime.TryParseExact(s[..10], "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d) ? d : null;
    public static string Iso(DateTime d) => d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
    public static string DayOf(string iso) => Date(iso)?.ToString("MMM d") ?? iso;
    public static J Of(object? value) => new(JsonSerializer.SerializeToNode(value));
    /// A number someone typed, with a comma or a point.
    public static double? Typed(string s) => double.TryParse(s.Trim().Replace(',', '.'), NumberStyles.Float, CultureInfo.InvariantCulture, out var d) && double.IsFinite(d) ? d : null;
    public double Loose => Node is JsonValue v && v.TryGetValue<string>(out var s) ? Typed(s) ?? 0 : Number;
}

sealed class HubError(string message, int code = 0) : Exception(message) { public int Code { get; } = code; }

readonly record struct MachineAddress(string Host, int Port)
{
    public Dictionary<string, object> Settings(J prior, string token, bool encrypted)
    {
        if (encrypted && prior["encrypted"].Node?.GetValueKind() is not (JsonValueKind.False or JsonValueKind.True))
            throw new HubError("Update Open Manager before using encrypted Wi-Fi.");
        if (Port == 65535) throw new HubError("Enter the helper's discovery port, usually 8765.");
        if (token.Length == 0 && (prior["token"].Text.Length == 0 || !Host.Equals(prior["host"].Text, StringComparison.OrdinalIgnoreCase)
            || Port != (prior["port"].Exists ? prior["port"].Int : 8765)))
            throw new HubError("Enter the pairing code shown on this Gym Monster.");
        if (token.Length > 0 && (token.Length is < 8 or > 256 || token == "***configured***" || token.Any(c => c < 33 || c > 126)))
            throw new HubError("Use the pairing code shown on the Gym Monster, without spaces or line breaks.");
        var body = new Dictionary<string, object> { ["host"] = Host, ["port"] = Port, ["encrypted"] = encrypted };
        if (token.Length > 0) body["token"] = token;
        return body;
    }

    public bool Matches(J saved, bool encrypted) =>
        saved["encrypted"].Node?.GetValueKind() == (encrypted ? JsonValueKind.True : JsonValueKind.False)
        && Host.Equals(saved["host"].Text, StringComparison.OrdinalIgnoreCase) && Port == saved["port"].Int;

    public static MachineAddress Parse(string input)
    {
        var invalid = new HubError("Use the local address shown by Open GM Helper, for example 192.168.1.50:8765.");
        var raw = input.Trim();
        if (raw.StartsWith("http://", StringComparison.OrdinalIgnoreCase)) raw = raw[7..];
        if (raw.EndsWith('/')) raw = raw[..^1];
        var parts = raw.Split(':');
        var host = parts[0].ToLowerInvariant();
        int port = 8765;
        if (parts.Length > 2 || (parts.Length == 2 && (!int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out port)
            || port is < 1 or > 65535))) throw invalid;
        if (IPAddress.TryParse(host, out var address))
        {
            var b = address.GetAddressBytes();
            if (b.Length != 4 || address.ToString() != host || !(b[0] is 10 or 127 ||
                b[0] == 172 && b[1] is >= 16 and <= 31 || b[0] == 192 && b[1] == 168 || b[0] == 169 && b[1] == 254))
                throw invalid;
        }
        else
        {
            var labels = host.Split('.');
            if (host.Length > 253 || host.StartsWith("0x", StringComparison.Ordinal) || !host.Any(char.IsAsciiLetter) ||
                (labels.Length > 1 && labels[^1] != "local") || labels.Any(s => s.Length is < 1 or > 63 ||
                    s.StartsWith('-') || s.EndsWith('-') || s.Any(c => !char.IsAsciiLetterOrDigit(c) && c != '-'))) throw invalid;
        }
        return new(host, port);
    }
}

static class DesktopEnvironment
{
    public static void Prepare(IDictionary<string, string?> environment, string home)
    {
        if (!string.IsNullOrEmpty(home)) environment["HOME"] = home;
        foreach (var name in environment.Keys.ToArray())
        {
            var key = name.ToUpperInvariant();
            if (key.Contains("API_KEY") || key.EndsWith("API_TOKEN") || key.StartsWith("OPENAI_") ||
                key.StartsWith("ANTHROPIC_") || key.StartsWith("CLAUDE_CODE_OAUTH") || key.StartsWith("GEMINI_API_"))
                environment.Remove(name);
        }
    }
}

/// Loopback transport. Fail closed on redirects and malformed successes.
/// A lost reply does not imply a failed save. Never replay a mutation.
sealed class ManagerClient(Func<Task<string>> address, HttpMessageHandler? handler = null)
{
    private readonly HttpClient http = new(handler ?? new HttpClientHandler { UseCookies = false, UseProxy = false, AllowAutoRedirect = false })
        { Timeout = TimeSpan.FromSeconds(120) };

    private async Task<byte[]> Send(string path, string method, object? body, string revision, bool export)
    {
        try
        {
            using var req = new HttpRequestMessage(new HttpMethod(method), $"{await address()}/api/v1/{path}");
            if (method != "GET" && revision.Length > 0) req.Headers.Add("X-OpenGM-Session", revision);
            if (body != null) req.Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json");
            using var res = await http.SendAsync(req);
            var data = await res.Content.ReadAsByteArrayAsync();
            if (res.IsSuccessStatusCode && (!export || res.Content.Headers.ContentType?.MediaType != "text/html")) return data;
            string why = "";
            try { why = new J(JsonNode.Parse(data))["error"].Text; } catch (JsonException) { }
            throw new HubError(why.Length > 0 ? why : $"Web Manager returned an error ({(int)res.StatusCode}).", (int)res.StatusCode);
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException)
        {
            throw new HubError(method == "GET"
                ? "Web Manager did not answer. Press F5 to try again."
                : "Web Manager did not answer. Check whether the change was saved before trying again.");
        }
    }

    public async Task<J> Api(string path, string method = "GET", object? body = null, string revision = "")
    {
        var bytes = await Send(path, method, body, revision, false);
        try
        {
            var node = JsonNode.Parse(bytes);
            if (node is JsonObject or JsonArray) return new(node);
        }
        catch (JsonException) { }
        throw new HubError("Web Manager returned an unexpected response. Check the result before trying again.");
    }

    public Task<byte[]> Download(string path) => Send(path, "GET", null, "", true);
}
