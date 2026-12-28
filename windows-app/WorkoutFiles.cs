using System.Text.Json;
using System.Text.Json.Nodes;

namespace OpenGM;

static partial class WorkoutFiles
{
    private static Hub hub => Hub.Shared;

    /// Builds editable exercises from a saved workout or an exported file.
    public static async Task<List<WorkoutItem>> Items(List<J> list, string unit)
    {
        static string Id(J e) => e["exercise_id"].Exists ? e["exercise_id"].Text : e["id"].Text;
        if (list.Count > 50) throw new HubError("Speediance allows 50 exercises in one workout.");
        if (list.Any(e => !long.TryParse(Id(e), out var id) || id <= 0)) throw new HubError("A workout is missing an exercise number.");
        var facts = new Dictionary<string, J>();
        await Task.WhenAll(list.Select(Id).Distinct().Select(async id =>
        {
            try { var f = await hub.Api("exercises/" + Hub.Esc(id)); lock (facts) facts[id] = f; }
            catch (HubError e) when (e.Code == 404) { lock (facts) facts[id] = J.Of(new { unavailable = true }); }
        }));
        return list.Select(e => RestoredItem(e, facts[Id(e)], unit, hub.Lbs)).ToList();
    }

    public static void Start(Draft d) { hub.Draft = d; hub.Saved = d.Print; }

    public static async Task Edit(string code)
    {
        await hub.Load("account"); var w = await hub.Api("workouts/" + Hub.Esc(code));
        if (w["id"].Long <= 0) throw new HubError("Speediance did not return a workout ID. Refresh the list and try again.");
        Start(new Draft { Id = w["id"].Long, Name = w["name"].Text, Items = await Items(w["exercises"].List, w["unit"].Text) });
    }

    public static async Task<object> Export(string code) { var w = await hub.Api("workouts/" + Hub.Esc(code)); return File(w["name"].Text, w["unit"].Text, await Items(w["exercises"].List, w["unit"].Text)); }
    public static async Task Import(string text)
    {
        if (System.Text.Encoding.UTF8.GetByteCount(text) > 8 * 1024 * 1024) throw new HubError("Choose a workout file of 8 MB or less.");
        J j; try { j = new(JsonNode.Parse(text)); } catch (JsonException) { j = default; }
        var all = j["exercises"].Exists ? [j] : j.List;
        if (all.Count == 0 || all.Any(w => w["exercises"].List.Count == 0)) throw new HubError("That is not an Open GM workout.");
        await hub.Load("account");
        if (all.Count == 1)
        {
            var d = new Draft { Name = all[0]["name"].Exists ? all[0]["name"].Text : "Custom workout" }; var empty = d.Print;
            d.Items = await Items(all[0]["exercises"].List, all[0]["unit"].Text); hub.Draft = d; hub.Saved = empty; return;
        }
        await hub.Load("workouts");
        if (all.Count + hub["workouts"]["workouts"].List.Count > 50) throw new HubError("These workouts would exceed Speediance’s limit of 50. Import fewer workouts or archive some first.");
        hub.Ask($"Add these {all.Count} workouts to your Speediance account?", $"Add {all.Count} workouts", async () =>
        {
            var n = 0;
            try
            {
                foreach (var w in all)
                {
                    try
                    {
                        var d = new Draft { Name = w["name"].Text, Items = await Items(w["exercises"].List, w["unit"].Text) };
                        if (d.Items.Any(x => x.Unavailable)) throw new HubError("Import this workout on its own to review unavailable exercises.");
                        SavedId(await hub.Api("workouts", "POST", d.Body)); n++;
                    }
                    catch (HubError e) { throw new HubError($"Added {n} of {all.Count}. {w["name"].Text}: {e.Message}"); }
                }
                hub.Say($"Added {n} workouts.");
            }
            finally { await hub.Attempt(() => hub.Load("workouts")); }
        }, false);
    }
}
