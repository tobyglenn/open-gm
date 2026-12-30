using System.Text.Json;

namespace OpenGM;

/// The position in the response identifies each occurrence, including repeated exercises.
readonly record struct WorkoutPreviewRow(string Name, int Sets)
{
    public static List<WorkoutPreviewRow> Rows(J workout)
    {
        if (workout["exercises"].Node is not System.Text.Json.Nodes.JsonArray)
            throw new HubError("Open Manager did not return the exercise list.");
        return workout["exercises"].List.Select(e => new WorkoutPreviewRow(
            string.IsNullOrWhiteSpace(e["name"].Text) ? "Exercise" : e["name"].Text.Trim(), e["sets"].List.Count)).ToList();
    }
}

// A workout being edited. The rules are the same as in the web builder and the Mac app.

sealed class WorkoutSet
{
    public int Reps, Rest, Mode = 1; public double Weight; public string Unit = "reps";
    public WorkoutSet(int reps, double weight, int rest) { Reps = reps; Weight = weight; Rest = rest; }
    public WorkoutSet(J j)
    {
        double Value(string name, double fallback)
        {
            var raw = j[name];
            return !raw.Exists || raw.Text.Length == 0 ? fallback : J.Typed(raw.Text) ?? double.NaN;
        }
        var reps = Value("reps", 0); var weight = Value("weight", 0);
        var rest = Value("rest", 60); var mode = Value("mode", 1);
        if (!(reps is >= 1 and <= 9999 && reps == Math.Round(reps) && weight is >= 0 and <= 250 &&
            rest is >= 0 and <= 600 && rest == Math.Round(rest) && mode is >= 1 and <= 3 && mode == Math.Round(mode)))
            throw new HubError("A set has an invalid target, weight, rest time or resistance mode.");
        Reps = (int)reps; Weight = weight; Rest = (int)rest; Mode = (int)mode;
        Unit = j["unit"].Text == "sec" ? "sec" : "reps";
    }
    public WorkoutSet Copy() => (WorkoutSet)MemberwiseClone();
    public object Body => new { reps = Reps, weight = Weight, rest = Rest, mode = Mode, unit = Unit };
}

/// What a set may hold, and what a new one starts with.
readonly record struct Rules(double WeightMin, double WeightMax, double Step, int RepsMin, int RepsMax, int RestMin, int RestMax, double Weight, int Reps, int Rest);

sealed class WorkoutItem
{
    public static readonly Dictionary<int, string> PresetNames = new() { [-1] = "Your own weights", [0] = "Rep maximum", [1] = "Gain muscle", [3] = "Stamina", [5] = "Strength" };
    public readonly string ExerciseId, Name, Muscle, Goal;   // the goal is reps, sec or kcal; empty when each set can choose
    public readonly bool OneSide, Barbell, Vita, Unavailable; public readonly List<int> Presets; public readonly List<(long Id, string Name)> Coaches; public readonly int? Cable; public readonly double Met;
    public long? Coach; public int Preset = -1; public List<WorkoutSet> Sets = [];

    public WorkoutItem(J f)
    {
        Unavailable = f["unavailable"].Bool;
        ExerciseId = f["exercise_id"].Text; Name = f["name"].Text; Muscle = f["muscle"].Text; Goal = f["goal"].Text; OneSide = f["one_side_at_a_time"].Bool; Barbell = f["barbell"].Bool; Vita = f["vita"].Bool;
        Presets = f["presets"].List.Select(p => p.Int).Where(p => p != -1 && PresetNames.ContainsKey(p)).ToList(); Coaches = f["coaches"].List.Select(c => (c["id"].Long, c["name"].Text)).ToList();
        Cable = int.TryParse(f["cable_position"].Text, out var c) ? c : null; Met = f["met"].Number > 0 ? f["met"].Number : 5; var preferred = f["preferred_variant_id"].Long;
        Coach = Coaches.Any(c => c.Id == preferred) ? preferred : Coaches.Count > 0 ? Coaches[0].Id : null;
    }

    public Rules Rules(bool lbs)
    {
        Rules r;
        switch (Preset)
        {
            case 0: r = new(1, 250, 1, 1, 99, 0, 300, 10, 10, 60); break;
            case 1: r = new(9, 13, 1, 8, 12, 45, 120, 13, 12, 60); break;
            case 3: r = new(15, 20, 1, 13, 20, 30, 180, 17, 15, 45); break;
            case 5: r = new(4, 9, 1, 2, 8, 60, 180, 7, 6, 90); break;
            default:
                var (low, high) = lbs ? OneSide ? (8.0, 110.0) : (15, 220) : OneSide ? (3.5, 50) : Barbell ? (7, 100) : (3.5, 100);
                r = new(low, high, lbs ? 1 : 0.5, 1, 99, 0, 300, Math.Clamp(10, low, high), 10, 60); break;
        }
        if (Vita) r = r with { WeightMin = 1, WeightMax = 10, Step = 1, Weight = 5 };
        if (Goal is "kcal" or "sec") { r = r with { RepsMin = 1, RepsMax = Goal == "kcal" ? 9999 : 3600 }; if (Preset == -1 && Goal == "sec") r = r with { Reps = 30 }; }
        return r;
    }

    public static double Snap(double v, double step, double low, double high) => Math.Clamp(Math.Round(v / step, MidpointRounding.AwayFromZero) * step, low, high);

    /// Three sets at the weight Speediance suggests.
    public void FillStart(bool lbs, double suggested)
    {
        var r = Rules(lbs); var w = suggested > 0 ? Snap(suggested, r.Step, r.WeightMin, r.WeightMax) : r.Weight;
        Sets = Enumerable.Range(0, OneSide ? 6 : 3).Select(_ => new WorkoutSet(r.Reps, w, r.Rest) { Unit = Goal == "sec" ? "sec" : "reps" }).ToList();
    }
    public void SetPreset(int p, bool lbs) { if (p == Preset) return; Preset = p; var r = Rules(lbs); foreach (var s in Sets) (s.Weight, s.Reps, s.Rest) = (r.Weight, r.Reps, r.Rest); }
    public void AddSet() => Sets.AddRange(Sets.TakeLast(OneSide ? 2 : 1).Select(s => s.Copy()).ToList());
    public void DropSet(int i) { var n = OneSide ? 2 : 1; if (Sets.Count <= n) return; var from = i / n * n; Sets.RemoveRange(from, Math.Min(n, Sets.Count - from)); }

    public string UnitOf(WorkoutSet s) => Goal.Length == 0 ? s.Unit : Goal;
    public object Body
    {
        get
        {
            var b = new Dictionary<string, object> { ["exercise_id"] = ExerciseId, ["name"] = Name, ["preset_id"] = Preset, ["both_sides_listed"] = true, ["sets"] = Sets.Select(s => s.Body) };
            if (Coach is { } c) b["variant_id"] = c;
            return b;
        }
    }
}

sealed class Draft
{
    public long? Id; public string Name = "Custom workout"; public List<WorkoutItem> Items = [];
    public object Body => new { name = string.IsNullOrWhiteSpace(Name) ? "Custom workout" : Name.Trim(), exercises = Items.Select(x => x.Body) };
    /// Everything that can be changed, as text, to see whether something was.
    public string Print => JsonSerializer.Serialize(new { Name, Body });
    private static double Active(WorkoutItem x) => x.Sets.Sum(s => x.UnitOf(s) switch { "sec" => s.Reps, "reps" => s.Reps * 3.0, _ => 0 });
    public double Volume => Items.Where(x => !x.Vita && x.Preset == -1).Sum(x => x.Sets.Where(s => x.UnitOf(s) == "reps").Sum(s => s.Reps * s.Weight));
    public double RestSeconds => Items.Sum(x => x.Sets.Sum(s => (double)s.Rest));
    public double Seconds => RestSeconds + Items.Sum(Active);
    public double Calories => Items.Sum(x => x.Met * 70 * Active(x) / 3600);
    public List<(string, double)> Muscles => Items.GroupBy(x => x.Muscle.Length == 0 ? "Other" : x.Muscle).Select(g => (g.Key, (double)g.Sum(x => x.OneSide ? (x.Sets.Count + 1) / 2 : x.Sets.Count))).OrderByDescending(g => g.Item2).ThenBy(g => g.Key).ToList();
}

static partial class WorkoutFiles
{
    private static readonly JsonSerializerOptions pretty = new() { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    public static double Convert(double w, string from, bool lbs)
    {
        if (from.Length == 0 || from == "lbs" == lbs) return w;
        return lbs ? Math.Round(w * 2.2, MidpointRounding.AwayFromZero) : Math.Round(w / 2.2 * 2, MidpointRounding.AwayFromZero) / 2;
    }

    /// The same file the web version and the Mac app make.
    public static object File(string name, string unit, List<WorkoutItem> items) => new
    {
        name, unit, exercises = items.Select(x => new { id = long.TryParse(x.ExerciseId, out var n) ? n : 0, title = x.Name, preset = x.Preset, variant_id = x.Coach, isUnilateralExpanded = x.OneSide, both_sides_listed = true, level = x.Vita, unavailable = x.Unavailable, sets = x.Sets.Select(s => s.Body) }),
    };
    public static byte[] Bytes(object content) => JsonSerializer.SerializeToUtf8Bytes(content, pretty);


    public static WorkoutItem RestoredItem(J e, J facts, string unit, bool lbs)
    {
        unit = unit.ToLowerInvariant();
        if (unit is not ("" or "kg" or "lbs")) throw new HubError("Use kg or lbs as the workout unit.");
        if (facts["unavailable"].Bool)
        {
            var name = e["name"].Text.Length == 0 ? e["title"].Text : e["name"].Text;
            var id = e["exercise_id"].Exists ? e["exercise_id"].Text : e["id"].Text;
            if (name.Length == 0) throw new HubError("This workout has an exercise that is not in your Speediance library.");
            facts = J.Of(new { exercise_id = id, name, unavailable = true, vita = e["level"].Bool,
                one_side_at_a_time = e["one_side_at_a_time"].Bool || e["isUnilateralExpanded"].Bool });
        }
        var x = new WorkoutItem(facts);
        var preset = e["preset_id"].Exists ? e["preset_id"] : e["preset"];
        if (preset.Exists)
        {
            if (!int.TryParse(preset.Text, out var value) || value < -1) throw new HubError("Check the exercise preset.");
            x.Preset = value;
        }
        var variant = e["variant_id"].Exists ? e["variant_id"] : e["selectedVariantId"];
        if (variant.Exists)
        {
            if (variant.Long <= 0) throw new HubError("Check the selected coach.");
            x.Coach = variant.Long;
        }
        foreach (var j in e["sets"].List)
        {
            var set = new WorkoutSet(j);
            if (x.Goal == "sec") set.Unit = "sec";
            if (x.Preset == -1 && !x.Vita) set.Weight = Convert(set.Weight, unit, lbs);
            var maxReps = x.Goal == "kcal" ? 9999 : set.Unit == "sec" ? 3600 : 999;
            if (set.Reps > maxReps || set.Weight > 250 || (x.Vita && (set.Weight < 1 || set.Weight > 10)) ||
                ((x.Vita || x.Preset != -1) && set.Weight != Math.Round(set.Weight)))
                throw new HubError($"Check the sets for {x.Name}.");
            x.Sets.Add(set);
        }
        if (x.OneSide && !e["both_sides_listed"].Bool && !e["isUnilateralExpanded"].Bool) x.Sets = x.Sets.SelectMany(s => new[] { s, s.Copy() }).ToList();
        if (x.Sets.Count == 0) throw new HubError($"{x.Name} has no sets.");
        return x;
    }

    public static long SavedId(J response, long? expected = null)
    {
        var id = response["id"].Long;
        if (!response["saved"].Bool || id <= 0 || (expected != null && id != expected))
            throw new HubError("Check My Workouts before trying again. The save was not confirmed.");
        return id;
    }
}
