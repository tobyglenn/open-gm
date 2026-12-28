import Foundation

public struct ParsedAction: Equatable, Sendable {
    public let action: String
    public let params: [String: String]
    public let bands: [String]
    public let matchedPhrase: String

    public init(action: String, params: [String: String] = [:], bands: [String] = [], matchedPhrase: String = "") {
        self.action = action
        self.params = params
        self.bands = bands
        self.matchedPhrase = matchedPhrase
    }

    /// What goes to the machine. The helper only accepts amounts as numbers, not as text.
    public var request: [String: Any] {
        var out: [String: Any] = params
        for key in ["weight", "from_weight", "to_weight", "delta", "max_kg"] {
            if let text = params[key], let amount = Double(text) { out[key] = amount }
        }
        if !bands.isEmpty { out["bands"] = bands }
        return out
    }
}

public struct ParseResult: Equatable, Sendable {
    public let matched: Bool
    public let reason: String?
    public let wakeWordMatched: Bool
    public let actions: [ParsedAction]
    public let raw: String
}

public final class CommandParser: @unchecked Sendable {
    private let contract: [String: Any]
    private let commands: [String: [String: Any]]
    private let pilatesBands: [String: [String: Any]]
    private let resistanceModes: [String: [String: Any]]
    private let assistanceModes: [String: [String: Any]]
    private let wakeDefault: String
    private let wakeAliases: [String]
    private let separators: [String]
    private let maxActions: Int

    private static let numberWords: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
        "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]
    private let softSeparator: String
    private let strip: [NSRegularExpression]
    private let natural: [(say: NSRegularExpression, means: String, modes: [String]?)]
    /// What to show somebody who asks what they can say: a title, examples, and the modes it works in (nil for all).
    public let help: [(title: String, say: [String], modes: [String]?)]
    private let unitAliases: [String: String] = [
        "kg": "kg", "kgs": "kg", "kilo": "kg", "kilos": "kg", "kilogram": "kg", "kilograms": "kg",
        "lb": "lbs", "lbs": "lbs", "pound": "lbs", "pounds": "lbs"
    ]

    public init(contractData: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: contractData) as? [String: Any] else {
            throw NSError(domain: "OpenGMVoice", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid voice-commands.json"])
        }
        self.contract = root
        self.commands = root["commands"] as? [String: [String: Any]] ?? [:]
        self.pilatesBands = root["pilates_bands"] as? [String: [String: Any]] ?? [:]
        self.resistanceModes = root["resistance_modes"] as? [String: [String: Any]] ?? [:]
        self.assistanceModes = root["assistance_modes"] as? [String: [String: Any]] ?? [:]
        let wake = root["wake_word"] as? [String: Any] ?? [:]
        self.wakeDefault = (wake["default"] as? String ?? "fred").lowercased()
        self.wakeAliases = (wake["aliases"] as? [String] ?? ["fred"]).map { $0.lowercased() }
        let spoken = root["natural"] as? [String: Any] ?? [:]
        self.strip = (spoken["strip"] as? [String] ?? []).compactMap { try? NSRegularExpression(pattern: $0) }
        self.natural = (spoken["rules"] as? [[String: Any]] ?? []).compactMap { r in
            guard let say = r["say"] as? String, let means = r["means"] as? String, let regex = try? NSRegularExpression(pattern: "^(?:" + say + ")$") else { return nil }
            return (regex, means, r["modes"] as? [String])
        }
        self.help = (root["help"] as? [[String: Any]] ?? []).compactMap { h in
            guard let title = h["title"] as? String, let say = h["say"] as? [String] else { return nil }
            return (title, say, h["modes"] as? [String])
        }
        let chaining = root["chaining"] as? [String: Any] ?? [:]
        self.separators = chaining["separators"] as? [String] ?? [" and then ", " then "]
        self.softSeparator = chaining["soft_separator"] as? String ?? " and "
        self.maxActions = chaining["max_actions"] as? Int ?? 2
    }

    public func parse(
        _ utterance: String,
        mode: String = "free_lift",
        wakeWordEnabled: Bool = false,
        wakeWord: String? = nil,
        bandKeyword: String = "band",
        customPhrases: [String: String] = [:],
        defaultUnit: String = "lbs",
        ringMode: Bool = false,
        predefinedGuided: Bool = true,
        guidedPilates: Bool = true
    ) -> ParseResult {
        var text = normalize(utterance)
        if text.isEmpty {
            return ParseResult(matched: false, reason: "empty", wakeWordMatched: false, actions: [], raw: utterance)
        }
        let chosen = normalize(wakeWord ?? wakeDefault)
        let targetWake = chosen.isEmpty ? wakeDefault : chosen
        var prefixes = Array(Set(["hey \(targetWake)", targetWake] + (targetWake == wakeDefault ? wakeAliases : [])))
        prefixes.sort { $0.count > $1.count }

        var wakeMatched = false
        for p in prefixes {
            if text == p {
                return ParseResult(matched: false, reason: "wake_word_only", wakeWordMatched: true, actions: [], raw: utterance)
            }
            if text.hasPrefix(p + " ") {
                wakeMatched = true
                text = String(text.dropFirst(p.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
                break
            }
        }
        if wakeWordEnabled && !wakeMatched {
            return ParseResult(matched: false, reason: "missing_wake_word", wakeWordMatched: false, actions: [], raw: utterance)
        }

        let normCustom = Dictionary(customPhrases.map { (normalize($0.key), $0.value) }, uniquingKeysWith: { _, last in last })

        func parseOne(_ seg: String, _ custom: [String: String]) -> [ParsedAction]? {
            if let target = custom[seg] {
                // A custom phrase must never change the meaning of a release, pause or cancel command.
                if let builtIn = parseSegment(seg, mode: mode, bandKeyword: bandKeyword.lowercased(), defaultUnit: defaultUnit,
                                              ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates),
                   VoiceGuard.alwaysAllowed.contains(builtIn.action) { return [builtIn] }
                if commands[target] != nil {
                    guard allowed(target, mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) else { return nil }
                    return [ParsedAction(action: target, matchedPhrase: seg)]
                }
                // A custom phrase may also stand for a whole spoken command, amounts included.
                return parseAll(normalize(target), [:])
            }
            return parseSegment(seg, mode: mode, bandKeyword: bandKeyword.lowercased(), defaultUnit: defaultUnit,
                                ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates).map { [$0] }
        }

        func parseAll(_ whole: String, _ custom: [String: String]) -> [ParsedAction]? {
            var found: [ParsedAction] = []
            for seg in splitChained(whole) {
                var got = parseOne(seg, custom)
                if got == nil, seg.contains(softSeparator) {
                    let halves = seg.components(separatedBy: softSeparator).map { parseOne($0.trimmingCharacters(in: .whitespaces), custom) }
                    if halves.allSatisfy({ $0 != nil }) { got = halves.flatMap { $0! } }
                }
                // Never run half of a chain: "change 5 to <garbled> then turn on" must not turn on.
                guard let got else { return nil }
                found += got
            }
            return found
        }

        let parsed = parseAll(text, normCustom) ?? []
        let tooMany = parsed.count > maxActions
        let actions = tooMany ? [] : parsed
        return ParseResult(
            matched: !actions.isEmpty,
            reason: actions.isEmpty ? (tooMany ? "too_many_actions" : "unrecognized_command") : nil,
            wakeWordMatched: wakeMatched,
            actions: actions,
            raw: utterance
        )
    }

    public func isProtectedByDefault(_ action: String) -> Bool {
        (commands[action]?["protected_default"] as? Bool) ?? false
    }

    /// Rewrites spoken numbers as digits ("one hundred thirty five" -> "135", "two point five" -> "2.5").
    static func wordsToDigits(_ text: String) -> String {
        let t = text.components(separatedBy: " ")
        func n(_ i: Int) -> Int? { i < t.count ? numberWords[t[i]] : nil }
        func w(_ i: Int) -> String { i < t.count ? t[i] : "" }
        var out: [String] = []
        var i = 0
        while i < t.count {
            let aHundred = t[i] == "a" && w(i + 1) == "hundred"
            guard var total = aHundred ? 1 : n(i) else { out.append(t[i]); i += 1; continue }
            var last = total
            i += 1
            if w(i) == "hundred", (1...9).contains(total) {
                total *= 100; last = 100; i += 1
                if w(i) == "and", n(i + 1) != nil { i += 1 }
                if let more = n(i), more > 0 { last = more; total += more; i += 1 }
            }
            if (20...90).contains(last), let ones = n(i), (1...9).contains(ones) { total += ones; i += 1 }
            var value = "\(total)"
            if w(i) == "point", let dec = n(i + 1), dec <= 9 { value += ".\(dec)"; i += 2 }
            out.append(value)
        }
        return out.joined(separator: " ")
    }

    private func normalize(_ s: String) -> String {
        let cleaned = s.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "(?<=\\d)\\.(?=\\d)", with: "\u{1}", options: .regularExpression) // keep decimal points
            .replacingOccurrences(of: "[.!?;:,]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\u{1}", with: ".")
            .replacingOccurrences(of: "(?<=[a-z])-(?=[a-z])", with: " ", options: .regularExpression) // "twenty-five"
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.wordsToDigits(cleaned)
    }

    private func splitChained(_ text: String) -> [String] {
        var parts = [text]
        for sep in separators {
            parts = parts.flatMap { p -> [String] in
                if p.contains(sep) {
                    return p.components(separatedBy: sep)
                        .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,")) }
                        .filter { !$0.isEmpty }
                }
                return [p]
            }
        }
        return parts
    }

    private func parseNumber(_ token: String) -> Double? {
        guard let n = Double(token), n.isFinite, n >= 0, n < Double(Int.max) else { return nil }
        return n
    }

    private func parseUnit(_ token: String?, fallback: String) -> String {
        guard let t = token, !t.isEmpty else { return fallback }
        return unitAliases[t.lowercased()] ?? fallback
    }

    private func allowed(_ action: String, mode: String, ringMode: Bool, predefinedGuided: Bool, guidedPilates: Bool) -> Bool {
        guard let spec = commands[action], let modes = spec["modes"] as? [String], modes.contains(mode) else {
            return false
        }
        if (spec["requires_ring_mode"] as? Bool) == true && !ringMode { return false }
        if action == "continue_training" && !predefinedGuided { return false }
        if action == "more_time_15s" && mode == "pilates" && !guidedPilates { return false }
        return true
    }

    private func matchGroups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, range: range), m.range == range else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            guard r.location != NSNotFound, let sr = Range(r, in: text) else { return "" }
            return String(text[sr])
        }
    }

    /// "2 pink bands and a blue band" gives pink, pink, blue; nil when it holds anything that is not a band.
    private func bandList(_ text: String, _ bandKeyword: String) -> [String]? {
        let filler: Set<String> = ["and", "a", "an", "the", "to", "another", "more", "band", "bands", bandKeyword, bandKeyword + "s"]
        var out: [String] = [], count = 0
        for t in text.split(separator: " ").map(String.init) {
            if pilatesBands[t] != nil { out += Array(repeating: t, count: max(count, 1)); count = 0 }
            else if let n = Int(t), (1...6).contains(n) { count = n }
            else if t == "both" || t == "double" { count = 2 }
            else if !filler.contains(t) { return nil }
        }
        return out.isEmpty || count > 0 ? nil : out
    }

    /// The exact wording first, then everyday ways of saying the same thing (the contract's "natural" rules).
    private func parseSegment(
        _ seg: String, mode: String, bandKeyword: String,
        defaultUnit: String, ringMode: Bool, predefinedGuided: Bool, guidedPilates: Bool
    ) -> ParsedAction? {
        func exact(_ s: String) -> ParsedAction? {
            parseExact(s, mode: mode, bandKeyword: bandKeyword, defaultUnit: defaultUnit, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates)
                .map { ParsedAction(action: $0.action, params: $0.params, bands: $0.bands, matchedPhrase: seg) }
        }
        if let found = exact(seg) { return found }
        var plain = seg.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        for s in strip { plain = s.stringByReplacingMatches(in: plain, range: NSRange(plain.startIndex..., in: plain), withTemplate: "").trimmingCharacters(in: .whitespaces) }
        if plain != seg, let found = exact(plain) { return found }
        let all = NSRange(plain.startIndex..., in: plain)
        for rule in natural where rule.modes?.contains(mode) != false {
            guard let m = rule.say.firstMatch(in: plain, range: all) else { continue }
            var means = rule.means
            for i in 1..<max(m.numberOfRanges, 2) {
                let part = i < m.numberOfRanges ? Range(m.range(at: i), in: plain).map { String(plain[$0]) } ?? "" : ""
                means = means.replacingOccurrences(of: "$\(i)", with: part)
            }
            if let found = exact(normalize(means)) { return found }
        }
        return nil
    }

    private func parseExact(
        _ rawSeg: String, mode: String, bandKeyword: String,
        defaultUnit: String, ringMode: Bool, predefinedGuided: Bool, guidedPilates: Bool
    ) -> ParsedAction? {
        let seg = rawSeg.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        guard !seg.isEmpty else { return nil }

        if let g = matchGroups("^(?:change|from)\\s+(\\d+(?:\\.\\d+)?)\\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?\\s+to\\s+(\\d+(?:\\.\\d+)?)\\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$", in: seg),
           let v1 = parseNumber(g[1]), let v2 = parseNumber(g[3]),
           allowed("change_weight", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
            if !g[2].isEmpty, !g[4].isEmpty, parseUnit(g[2], fallback: defaultUnit) != parseUnit(g[4], fallback: defaultUnit) { return nil }
            let u = parseUnit(g[4].isEmpty ? g[2] : g[4], fallback: defaultUnit)
            return ParsedAction(action: "change_weight", params: ["from_weight": "\(v1)", "to_weight": "\(v2)", "unit": u], matchedPhrase: seg)
        }

        if let g = matchGroups("^(?:set extra(?: weight)?(?: to)?|extra weight)\\s+(\\d+(?:\\.\\d+)?)\\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$", in: seg),
           let v = parseNumber(g[1]),
           allowed("set_extra_weight", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
            return ParsedAction(action: "set_extra_weight", params: ["weight": "\(v)", "unit": parseUnit(g[2], fallback: defaultUnit)], matchedPhrase: seg)
        }

        if let g = matchGroups("^(?:set(?: the)?(?: weight)?(?: to)?|weight)\\s+(\\d+(?:\\.\\d+)?)\\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$", in: seg),
           let v = parseNumber(g[1]),
           allowed("set_weight", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
            return ParsedAction(action: "set_weight", params: ["weight": "\(v)", "unit": parseUnit(g[2], fallback: defaultUnit)], matchedPhrase: seg)
        }

        if let g = matchGroups("^(?:add|increase by|up|plus)\\s+(\\d+(?:\\.\\d+)?)\\s*levels?$", in: seg),
           let v = parseNumber(g[1]),
           allowed("add_levels", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
            guard let levels = Int(exactly: v), (1...20).contains(levels) else { return nil }
            return ParsedAction(action: "add_levels", params: ["delta": "\(levels)"], matchedPhrase: seg)
        }

        if let g = matchGroups("^(?:remove|decrease by|down|minus)\\s+(\\d+(?:\\.\\d+)?)\\s*levels?$", in: seg),
           let v = parseNumber(g[1]),
           allowed("remove_levels", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
            guard let levels = Int(exactly: v), (1...20).contains(levels) else { return nil }
            return ParsedAction(action: "remove_levels", params: ["delta": "\(levels)"], matchedPhrase: seg)
        }

        if let g = matchGroups("^(?:add|increase by|up|plus)\\s+(\\d+(?:\\.\\d+)?)\\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$", in: seg),
           let v = parseNumber(g[1]),
           allowed("add_weight", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
            return ParsedAction(action: "add_weight", params: ["delta": "\(v)", "unit": parseUnit(g[2], fallback: defaultUnit)], matchedPhrase: seg)
        }

        if let g = matchGroups("^(?:remove|decrease by|drop|down|minus)\\s+(\\d+(?:\\.\\d+)?)\\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$", in: seg),
           let v = parseNumber(g[1]),
           allowed("remove_weight", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
            return ParsedAction(action: "remove_weight", params: ["delta": "\(v)", "unit": parseUnit(g[2], fallback: defaultUnit)], matchedPhrase: seg)
        }

        if mode == "pilates" {
            if ["remove all bands", "clear bands", "all bands off", "remove all \(bandKeyword)s"].contains(seg) {
                return ParsedAction(action: "remove_all_bands", matchedPhrase: seg)
            }
            if let g = matchGroups("^(add|remove|set)\\s+(?:bands?\\s+)?(.+)$", in: seg) {
                if let tokens = bandList(g[2], bandKeyword) {
                    let act = g[1] == "add" ? "add_band" : (g[1] == "remove" ? "remove_band" : "set_bands")
                    let maxKg = tokens.reduce(0.0) { acc, c in acc + (pilatesBands[c]?["max_kg"] as? Double ?? 0.0) }
                    return ParsedAction(action: act, params: ["max_kg": String(format: "%.1f", maxKg)], bands: tokens, matchedPhrase: seg)
                }
            }
        }

        for (k, spec) in resistanceModes {
            let aliases = (spec["aliases"] as? [String] ?? []).map(normalize)
            if aliases.contains(where: { seg == "set \($0)" || seg == "set \($0) mode" || seg == "\($0) mode" }),
               allowed("set_mode", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
                return ParsedAction(action: "set_mode", params: ["mode": k], matchedPhrase: seg)
            }
        }

        for (k, spec) in assistanceModes {
            let aliases = (spec["aliases"] as? [String] ?? []).map(normalize)
            if aliases.contains(where: { seg == "set \($0)" || seg == $0 }),
               allowed("set_assistance", mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
                return ParsedAction(action: "set_assistance", params: ["level": k], matchedPhrase: seg)
            }
        }

        var pairs: [(String, String)] = []
        for (action, spec) in commands {
            for p in (spec["phrases"] as? [String] ?? []) {
                pairs.append((normalize(p), action))
            }
        }
        pairs.sort { $0.0.count > $1.0.count }
        for (p, action) in pairs {
            if seg == p && allowed(action, mode: mode, ringMode: ringMode, predefinedGuided: predefinedGuided, guidedPilates: guidedPilates) {
                return ParsedAction(action: action, matchedPhrase: p)
            }
        }
        return nil
    }
}
