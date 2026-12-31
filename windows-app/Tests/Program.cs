using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using OpenGM;

// Pure model and transport checks, runnable on any .NET 10 host. All requests
// are intercepted in memory. The Windows-only WPF checks live in SelfTest.cs.
if (args is ["announce", var announcedPort, var seconds])
{
    // A manual check from another device: dns-sd -L "OpenGM-PC test" _opengm._tcp
    using var live = new PhoneBeacon("PC test", int.Parse(announcedPort), new string('a', 64), PhoneBeacon.Addresses());
    live.Start(); await Task.Delay(TimeSpan.FromSeconds(int.Parse(seconds))); return;
}
int checks = 0;
void Check(bool ok, string label)
{
    if (!ok) throw new InvalidOperationException(label);
    checks++;
}

void Reject(Action work, string label)
{
    try { work(); }
    catch (HubError) { checks++; return; }
    throw new InvalidOperationException(label);
}

async Task RejectRequest(Func<Task> work, int code)
{
    try { await work(); }
    catch (HubError e) { Check(e.Code == code, $"Expected HTTP {code}, saw {e.Code}"); return; }
    throw new InvalidOperationException($"Bad response accepted ({code})");
}

var repeated = Enumerable.Range(0, 34).Select(i => new {
    exercise_id = i % 17, name = $"Move {i % 17}", sets = Enumerable.Repeat(new { reps = 8 }, i % 4)
}).ToList();
var rows = WorkoutPreviewRow.Rows(J.Of(new { name = "Warrior 2", exercises = repeated }));
Check(rows.Select(r => r.Name).SequenceEqual(repeated.Select(e => e.name)), "Workout preview lost exercise order or repetitions");
Check(rows.Select(r => r.Sets).SequenceEqual(repeated.Select(e => e.sets.Count())), "Workout preview changed set counts");
Check(WorkoutPreviewRow.Rows(J.Of(new { exercises = Array.Empty<object>() })).Count == 0, "Expected empty workout");
Reject(() => WorkoutPreviewRow.Rows(J.Of(new { exercises = 34 })), "Expected exercise list, got a count");

const long group = 9_007_199_254_740_999;
const long variant = 9_007_199_254_740_997;
var facts = J.Of(new {
    exercise_id = group.ToString(), name = "Curl", one_side_at_a_time = true,
    preferred_variant_id = variant, coaches = new[] { new { id = 1L }, new { id = variant } },
    presets = new[] { -1, 0, 1, 5 }
});
Check(new WorkoutItem(facts).Coach == variant, "Preferred coach lost");
var input = J.Of(new { preset = 0, variant_id = variant, sets = new[] { new { reps = 10, weight = 13, rest = 0, mode = 2 } } });
var item = WorkoutFiles.RestoredItem(input, facts, "kg", true);
Check(item.Sets.Count == 2 && !ReferenceEquals(item.Sets[0], item.Sets[1]), "Sets must be editable by side");
Check(item.Sets[0] is { Rest: 0, Weight: 13, Mode: 2 }, "Rest, mode or preset changed");
var file = WorkoutFiles.Bytes(WorkoutFiles.File("Lift", "lbs", [item]));
var row = new J(JsonNode.Parse(file))["exercises"][0];
Check((row["id"].Long, row["variant_id"].Long) == (group, variant), "Large IDs were rounded");
var restored = WorkoutFiles.RestoredItem(row, facts, "lbs", false);
Check(restored.Preset == 0 && restored.Coach == variant, "Import lost the rep maximum or coach");
Check(restored.Sets.Count == 2 && restored.Sets[1].Weight == 13, "Import expanded or converted an existing preset");
var old = WorkoutFiles.RestoredItem(row, J.Of(new { unavailable = true }), "lbs", false);
Check(old.Unavailable && old.Name == "Curl" && old.ExerciseId == group.ToString(), "Unavailable exercise was lost");
Check(old.Sets.Count == 2 && old.Coach == variant, "Unavailable exercise data changed");
Check(WorkoutFiles.Convert(45, "lbs", false) == 20.5, "Unit conversion");
var timed = new WorkoutItem(J.Of(new { goal = "sec" }));
timed.FillStart(false, 0);
Check(timed.Sets[0] is { Unit: "sec", Reps: 30 }, "Timed movement default");
foreach (var bad in new[] { "NaN", "Infinity", "2.4", "-1", "1e200", "invalid" })
    Reject(() => new WorkoutSet(J.Of(new { reps = bad })), $"Accepted target {bad}");
Reject(() => WorkoutFiles.RestoredItem(input, facts, "tonnes", false), "Accepted invalid unit");
Reject(() => new WorkoutSet(J.Of(new { reps = 1, weight = "NaN" })), "Invalid weight");
Reject(() => WorkoutFiles.SavedId(J.Of(new { saved = false, id = group })), "False success");
Reject(() => WorkoutFiles.SavedId(J.Of(new { saved = true, id = group }), variant), "Wrong edit ID");
Check(WorkoutFiles.SavedId(J.Of(new { saved = true, id = group }), group) == group, "Valid receipt");
var draft = new Draft { Id = group, Name = "Lift", Items = [restored] };
var before = draft.Print;
draft.Items[0].Sets[0].Reps++;
Check(before != draft.Print, "Edited set did not mark the draft dirty");
Check(J.Date("2025-02-29") == null && J.Date("2024-02-29T08:01")?.Day == 29, "Calendar validation");
Check(MachineAddress.Parse("http://192.168.10.29:18765/") == new MachineAddress("192.168.10.29", 18765), "Helper endpoint");
Check(MachineAddress.Parse("Gym.local") == new MachineAddress("gym.local", 8765), "Local hostname");
foreach (var bad in new[] { "8.8.8.8", "https://example.org", "user@localhost", "gym.local/path", "localhost:70000", "192.168.0.10:abc", "127.1", "192.168.1.3?token=x", "172.32.0.1" })
    Reject(() => MachineAddress.Parse(bad), $"Accepted address {bad}");

var machine = MachineAddress.Parse("gym.local:8765");
var saved = J.Of(new { host = "gym.local", port = 8765, token = "***configured***", encrypted = false });
var oldManager = J.Of(new { host = "gym.local", port = 8765, token = "***configured***" });
var secure = machine.Settings(saved, "", true);
var original = machine.Settings(saved, "test-code", false);
Check(secure["encrypted"] is true && !secure.ContainsKey("token"), "Mode switch should reuse the saved code");
Check(original["encrypted"] is false && (string)original["token"] == "test-code", "Original Wi-Fi must be explicit");
Check(machine.Matches(saved, false) && !machine.Matches(saved, true) && !machine.Matches(oldManager, false), "Manager readback must confirm a boolean mode");
Check(!MachineAddress.Parse("other.local").Matches(saved, false), "Incorrect helper address accepted");
Reject(() => machine.Settings(oldManager, "test-code", true), "Sent credentials to an old Manager in encrypted mode");
Reject(() => MachineAddress.Parse("other.local").Settings(saved, "", false), "Reused pairing code for a new host");
Reject(() => MachineAddress.Parse("gym.local:8766").Settings(saved, "", true), "Reused pairing code for a new port");
Reject(() => MachineAddress.Parse("gym.local:65535").Settings(saved, "test-code", true), "Missing TLS port");
foreach (var bad in new[] { "x", "***configured***", "test code", new string('x', 257) })
    Reject(() => machine.Settings(saved, bad, false), "Accepted invalid code");
var env = new Dictionary<string, string?> { ["HOME"] = "/old", ["PATH"] = "/bin", ["openai_api_key"] = "x",
    ["ANTHROPIC_AUTH_TOKEN"] = "x", ["CLAUDE_CODE_OAUTH_TOKEN"] = "x", ["GOOGLE_API_KEY"] = "x", ["GEMINI_API_TOKEN"] = "x" };
DesktopEnvironment.Prepare(env, "/test");
Check(env.Count == 2 && env["HOME"] == "/test" && env["PATH"] == "/bin", "Manager inherited API credentials or lost the desktop home");
var handler = new FixtureHandler();
var client = new ManagerClient(() => Task.FromResult("http://127.0.0.1:12345"), handler);
Check((await client.Api("account", revision: "rev"))["unit"].Text == "kg", "Account read failed");
Check(handler.LastRevision == null, "Unexpected revision on read");
await RejectRequest(() => client.Api("conflict", "POST", draft.Body, "rev"), 409);
Check(handler.LastRevision == "rev" && handler.LastBody.Contains("variant_id"), "Lost revision or write body");
await RejectRequest(() => client.Api("redirect"), 302);
await RejectRequest(() => client.Api("login"), 0);
await RejectRequest(() => client.Download("login"), 200);
var attempts = handler.Calls;
await RejectRequest(() => client.Api("disconnected", "PUT", draft.Body, "rev"), 0);
Check(handler.Calls == attempts + 1, "Replayed an ambiguous write");
await MachineChecks.Run(Check);

var asking = PhoneRequest.Read(J.Of(new { requests = new object[] {
    new { id = "one", name = "iPhone", address = "192.168.1.9", requires_code = true }, new { id = "two", name = "No code", address = "192.168.1.8", requires_code = false } } }));
Check(asking is [{ Id: "one", Name: "iPhone" }], "A phone without a code was offered");
Check(PhoneRequest.Code(" 12ab-34cd ") == "12AB34CD" && PhoneRequest.Code("12AB34C") == null && PhoneRequest.Code("12AB34CG") == null, "Pairing code format");
var yes = asking[0].Decision(true, "12ab 34cd", true);
Check((string)yes["verification_code"] == "12AB34CD" && !yes.ContainsKey("manager_only") && !yes.Keys.Any(k => k.StartsWith("helper")), "Approval must use the saved Gym Monster");
Check((bool)asking[0].Decision(true, "12AB34CD", false)["manager_only"], "Approval without a Gym Monster");
Check(asking[0].Decision(false, "", true).Count == 2, "Denial carries nothing else");
Reject(() => asking[0].Decision(true, "", true), "Approved without a code");
Reject(() => { _ = new PhoneBeacon("PC", 5002, "not a pin", []); }, "Announced without a certificate");
using var quiet = new PhoneBeacon(new string('é', 60), 5002, new string('b', 64), []);
byte[] Question(string name, byte flags = 0) => [0, 0, flags, 0, 0, 1, 0, 0, 0, 0, 0, 0, .. name.Split('.').SelectMany(p => (byte[])[(byte)p.Length, .. Encoding.UTF8.GetBytes(p)]), 0, 0, 12, 0, 1];
Check(quiet.Asks(Question("_OpenGM._tcp.local")) && !quiet.Asks(Question("_http._tcp.local")) && !quiet.Asks(Question("_opengm._tcp.local", 0x84)), "Answered the wrong question");
Check(!quiet.Asks([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 12]) && !quiet.Asks([1, 2, 3]) && !quiet.Asks([0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 60, 1]), "Malformed question");
var said = quiet.Reply(IPAddress.Parse("192.168.1.20"), 120);
Check(said.Length < 1200 && Encoding.UTF8.GetString(said) is var words && words.Contains("manager_port=5002") && words.Contains("pairing=2") && words.Contains("ipv4=192.168.1.20") && !words.Contains('\uFFFD'.ToString() + "manager"), "Announcement is incomplete");
Check(PhoneBeacon.Local(IPAddress.Parse("172.16.0.4")) && !PhoneBeacon.Local(IPAddress.Parse("8.8.8.8")) && !PhoneBeacon.Local(IPAddress.IPv6Loopback), "Announced a public address");
await RemoteChecks.Run(Check);
Console.WriteLine($"{checks} desktop model and transport checks passed");

sealed class FixtureHandler : HttpMessageHandler
{
    public int Calls { get; private set; }
    public string? LastRevision { get; private set; }
    public string LastBody { get; private set; } = "";
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Calls++;
        LastRevision = request.Headers.TryGetValues("X-OpenGM-Session", out var values) ? values.Single() : null;
        LastBody = request.Content == null ? "" : await request.Content.ReadAsStringAsync(cancellationToken);
        return request.RequestUri?.AbsolutePath switch
        {
            "/api/v1/account" => new(HttpStatusCode.OK) { Content = new StringContent("""{"unit":"kg"}""") },
            "/api/v1/conflict" => new(HttpStatusCode.Conflict) { Content = new StringContent("""{"error":"Account changed"}""") },
            "/api/v1/redirect" => new(HttpStatusCode.Found),
            "/api/v1/login" => new(HttpStatusCode.OK) { Content = new StringContent("<html>Sign in</html>", Encoding.UTF8, "text/html") },
            "/api/v1/disconnected" => throw new HttpRequestException("No response"),
            _ => throw new InvalidOperationException("Unexpected path")
        };
    }
}
