import Foundation

// MARK: - §90 map rules

/// §90.2 a rule: which servers, which maps, and the optional conditions.
struct MapRule: Codable, Sendable, Equatable, Identifiable {
    static let maxRules = 50
    static let maxPatterns = 20
    static let playersRange = 0...64
    static let freeSlotsRange = 0...4

    enum Scope: Sendable, Equatable {
        case server(UUID)
        case allWatched
    }

    var id: UUID
    var scope: Scope
    var maps: [String]
    var minPlayers: Int?
    var minFreeSlots: Int?
    var enabled: Bool

    init(id: UUID = UUID(), scope: Scope, maps: [String], minPlayers: Int? = nil, minFreeSlots: Int? = nil, enabled: Bool = true) {
        self.id = id
        self.scope = scope
        self.maps = maps
        self.minPlayers = minPlayers
        self.minFreeSlots = minFreeSlots
        self.enabled = enabled
    }

    enum Problem: Sendable, Equatable {
        case noMaps
        case tooManyPatterns
        case invalidPattern(String)
        case numbers

        var text: String {
            switch self {
            case .noMaps: return L10n.text(.mapruleInvalidNoMaps)
            case .tooManyPatterns: return L10n.text(.mapruleLimitPatterns)
            case .invalidPattern(let pattern): return L10n.format(.mapruleInvalidPattern, pattern)
            case .numbers: return L10n.text(.mapruleInvalidNumbers)
            }
        }
    }

    /// The first thing wrong with the rule, or `nil`.
    var problem: Problem? {
        if maps.isEmpty { return .noMaps }
        if maps.count > Self.maxPatterns { return .tooManyPatterns }
        if let bad = maps.first(where: { !MapPattern.isValid($0) }) { return .invalidPattern(bad) }
        if let minPlayers, !Self.playersRange.contains(minPlayers) { return .numbers }
        if let minFreeSlots, !Self.freeSlotsRange.contains(minFreeSlots) { return .numbers }
        return nil
    }

    var isValid: Bool { problem == nil }

    /// The rule runs on this server (the server must be watched too: §90.3).
    func applies(to serverID: UUID) -> Bool {
        switch scope {
        case .server(let id): return id == serverID
        case .allWatched: return true
        }
    }

    /// `de_dust2 · cs_* · ≥ 4 players`
    var summary: String {
        var parts = [maps.joined(separator: ", ")]
        if let minPlayers { parts.append(L10n.format(.mapruleCondPlayers, String(minPlayers))) }
        if let minFreeSlots { parts.append(L10n.format(.mapruleCondFree, String(minFreeSlots))) }
        return parts.joined(separator: " · ")
    }
}

extension MapRule.Scope: Codable {
    private enum CodingKeys: String, CodingKey { case type, serverID }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "server": self = .server(try container.decode(UUID.self, forKey: .serverID))
        case "allWatched": self = .allWatched
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .server(let id):
            try container.encode("server", forKey: .type)
            try container.encode(id, forKey: .serverID)
        case .allWatched:
            try container.encode("allWatched", forKey: .type)
        }
    }
}

/// §90.2 a map pattern: an exact name or a name with one `*` at the end; not case sensitive.
enum MapPattern {
    static let maxLength = 64

    static func isValid(_ pattern: String) -> Bool {
        guard !pattern.isEmpty, pattern.count <= maxLength else { return false }
        let stars = pattern.filter { $0 == "*" }.count
        if stars > 1 || (stars == 1 && !pattern.hasSuffix("*")) { return false }
        return pattern.unicodeScalars.allSatisfy { scalar in
            scalar == "*" || scalar == "_" || scalar == "-" || scalar == "." || scalar == "/"
                || ("0"..."9").contains(scalar) || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
        }
    }

    static func matches(_ pattern: String, map: String) -> Bool {
        let pattern = pattern.lowercased()
        let map = map.lowercased()
        if pattern.hasSuffix("*") { return map.hasPrefix(String(pattern.dropLast())) }
        return pattern == map
    }

    /// Text of the editor (lines or commas) → patterns; trimmed, empty entries and repeats (any case) dropped.
    static func parse(_ text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for part in text.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == ";" }) {
            let pattern = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pattern.isEmpty, seen.insert(pattern.lowercased()).inserted { result.append(pattern) }
        }
        return result
    }
}

enum MapRuleError: Error, Sendable, Equatable {
    case invalid(MapRule.Problem)
    case tooManyRules
    case notFound

    var text: String {
        switch self {
        case .invalid(let problem): return problem.text
        case .tooManyRules: return L10n.text(.mapruleLimitRules)
        case .notFound: return L10n.text(.mapruleEmpty)
        }
    }
}

/// `map-rules.json` (§90.6): the rules of this Mac; the sync file carries them too.
struct MapRuleStore: Sendable {
    let fileURL: URL

    func load() -> [MapRule] {
        guard let data = try? Data(contentsOf: fileURL),
              let rules = try? HistoryCoding.makeDecoder().decode([MapRule].self, from: data) else { return [] }
        return rules.filter(\.isValid).prefix(MapRule.maxRules).map { $0 }
    }

    func save(_ rules: [MapRule]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try HistoryCoding.makeEncoder(pretty: true).encode(rules).write(to: fileURL, options: .atomic)
    }
}

// MARK: Evaluation

/// What a rule needs from a server's newest answer.
struct MapRuleObservation: Sendable, Equatable {
    var map: String
    var players: Int?
    var maxPlayers: Int?
}

/// One rule that fired.
struct MapRuleMatch: Sendable, Equatable {
    var rule: MapRule
    var map: String
    var players: Int?
    var maxPlayers: Int?

    var isFull: Bool {
        guard let players, let maxPlayers, maxPlayers > 0 else { return false }
        return players >= maxPlayers
    }
}

struct MapRuleOutcome: Sendable, Equatable {
    var matches: [MapRuleMatch]
    /// The rules seen in this map session (a rule not seen yet is read as a baseline, silently).
    var seen: Set<UUID>
    /// The rules that fired (or already matched when they were first seen) in this map session.
    var fired: Set<UUID>
}

enum MapRuleEvaluator {
    /// §90.3 all conditions: a pattern matches the map, enough players, enough free slots. A condition that cannot be
    /// checked (no player count in the reply) does not hold.
    static func satisfied(_ rule: MapRule, _ observation: MapRuleObservation) -> Bool {
        guard rule.maps.contains(where: { MapPattern.matches($0, map: observation.map) }) else { return false }
        if let minPlayers = rule.minPlayers {
            guard let players = observation.players, players >= minPlayers else { return false }
        }
        if let minFree = rule.minFreeSlots {
            guard let players = observation.players, let maxPlayers = observation.maxPlayers,
                  maxPlayers - players >= minFree else { return false }
        }
        return true
    }

    /// One watched server's check. `previous` is the baseline before it (`nil` = first observation); the session
    /// memory is the one stored with the baseline. First observation / first map seen: nothing fires, what already
    /// matches counts as fired. A new map starts a new session and can fire at once. Within a session each rule fires
    /// once; a rule not seen yet in the session (created or turned on meanwhile) is a baseline, not a match.
    static func evaluate(rules: [MapRule], serverID: UUID, watched: Bool, previous: WatchSnapshot?,
                         observation: MapRuleObservation?) -> MapRuleOutcome? {
        guard watched, let observation else { return nil }           // not watched: no rule runs, nothing is remembered
        let applicable = rules.filter { $0.enabled && $0.isValid && $0.applies(to: serverID) }
        let ids = Set(applicable.map(\.id))
        let matching = applicable.filter { satisfied($0, observation) }
        guard let previous, let previousMap = previous.map else {
            return MapRuleOutcome(matches: [], seen: ids, fired: Set(matching.map(\.id)))
        }
        if previousMap.lowercased() != observation.map.lowercased() {
            let fired = Set(matching.map(\.id))
            return MapRuleOutcome(matches: matching.map { match($0, observation) }, seen: ids, fired: fired)
        }
        var seen = Set(previous.ruleSeen ?? []).intersection(ids)
        var fired = Set(previous.ruleFired ?? []).intersection(ids)
        var matches: [MapRuleMatch] = []
        for rule in applicable {
            let isMatching = matching.contains { $0.id == rule.id }
            if !seen.contains(rule.id) {
                seen.insert(rule.id)
                if isMatching { fired.insert(rule.id) }            // baseline: it was already so
            } else if isMatching, !fired.contains(rule.id) {
                fired.insert(rule.id)
                matches.append(match(rule, observation))
            }
        }
        return MapRuleOutcome(matches: matches, seen: seen, fired: fired)
    }

    private static func match(_ rule: MapRule, _ observation: MapRuleObservation) -> MapRuleMatch {
        MapRuleMatch(rule: rule, map: observation.map, players: observation.players, maxPlayers: observation.maxPlayers)
    }

    /// §90.3 the editor line "Right now already on de_dust2 (12/20)": the rule's maps against the server's newest answer.
    static func alreadyOn(_ rule: MapRule, info: ServerInfo?) -> MapRuleObservation? {
        guard let map = info?.map, !map.isEmpty else { return nil }
        let observation = MapRuleObservation(map: map, players: info?.players, maxPlayers: info?.maxPlayers)
        return satisfied(rule, observation) ? observation : nil
    }
}

// MARK: Text

enum MapRuleText {
    /// §90.4 "**X** → de_dust2 (14/20)"; Join, and "Notify When a Slot Opens" while the server is full.
    static func notification(for match: MapRuleMatch, serverID: UUID, label: String, checkedAt: Date) -> NotificationContent {
        let body = L10n.format(.mapruleNotifyBody, label, match.map, match.players.map(String.init) ?? "?",
                               match.maxPlayers.map(String.init) ?? "?")
        var content = NotificationContent(
            key: ["mapRule", serverID.uuidString, match.rule.id.uuidString, match.map, String(Int(checkedAt.timeIntervalSince1970))]
                .joined(separator: "|"),
            title: L10n.text(.mapruleNotifyTitle), body: body, category: .mapRule)
        content.serverID = serverID
        content.mapRuleMatch = true
        content.serverFull = match.isFull
        return content
    }

    static func alreadyOnLine(_ observation: MapRuleObservation) -> String {
        L10n.format(.mapruleAlreadyOn, observation.map, observation.players.map(String.init) ?? "?",
                    observation.maxPlayers.map(String.init) ?? "?")
    }
}
