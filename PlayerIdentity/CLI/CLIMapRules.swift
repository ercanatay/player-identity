import Foundation

// §90.6 `playeridentityctl maprules list|add|remove [--json]`: edits `map-rules.json` (the file the app reads at every
// watch check). Exit codes: 0 done, 1 usage, 2 not found / the file could not be written. Rules only run on watched
// servers: an `add` for a server that is not watched says so.

enum MapRulesCommand: Sendable, Equatable {
    case list
    case add(server: CLIHostPortValue?, maps: [String], minPlayers: Int?, minFreeSlots: Int?)
    case remove(id: String)
}

struct CLIHostPortValue: Sendable, Equatable {
    var host: String
    var port: Int
}

extension CLIParser {
    static func parseMapRules(_ rest: [String], options: [String: String], flags: Set<String>, json: Bool) -> Result<CLICommand, CLIUsageError> {
        let allowed: Set<String>
        switch rest.first {
        case "list": allowed = []
        case "add": allowed = ["--server", "--maps", "--min-players", "--min-free-slots"]
        case "remove": allowed = []
        default: return .failure(CLIUsageError(message: "maprules needs list, add or remove"))
        }
        if let bad = options.keys.first(where: { !allowed.contains($0) }) {
            return .failure(CLIUsageError(message: "\(bad) is not valid for maprules \(rest[0])"))
        }
        if flags.contains("--all-watched"), rest.first != "add" {
            return .failure(CLIUsageError(message: "--all-watched is only valid for maprules add"))
        }
        switch rest[0] {
        case "list":
            guard rest.count == 1 else { return .failure(CLIUsageError(message: "maprules list takes no arguments")) }
            return .success(.mapRules(.list, json: json))
        case "remove":
            guard rest.count == 2, !rest[1].isEmpty else { return .failure(CLIUsageError(message: "maprules remove needs one <id>")) }
            return .success(.mapRules(.remove(id: rest[1]), json: json))
        default:
            guard rest.count == 1 else { return .failure(CLIUsageError(message: "maprules add takes only options")) }
            let all = flags.contains("--all-watched")
            var server: CLIHostPortValue?
            if let text = options["--server"] {
                guard !all else { return .failure(CLIUsageError(message: "use --server or --all-watched, not both")) }
                guard let target = CLIHostPort.parse(text) else { return .failure(CLIUsageError(message: "invalid --server: \(text)")) }
                server = CLIHostPortValue(host: target.host, port: target.port)
            } else if !all {
                return .failure(CLIUsageError(message: "maprules add needs --server <host[:port]> or --all-watched"))
            }
            guard let mapsText = options["--maps"] else { return .failure(CLIUsageError(message: "maprules add needs --maps")) }
            let maps = MapPattern.parse(mapsText)
            func number(_ name: String, _ range: ClosedRange<Int>) -> Result<Int?, CLIUsageError> {
                guard let text = options[name] else { return .success(nil) }
                guard let value = Int(text), range.contains(value) else {
                    return .failure(CLIUsageError(message: "\(name) must be \(range.lowerBound) to \(range.upperBound)"))
                }
                return .success(value)
            }
            let players: Int?
            let free: Int?
            switch (number("--min-players", MapRule.playersRange), number("--min-free-slots", MapRule.freeSlotsRange)) {
            case (.success(let p), .success(let f)): players = p; free = f
            case (.failure(let error), _), (_, .failure(let error)): return .failure(error)
            }
            let probe = MapRule(scope: .allWatched, maps: maps, minPlayers: players, minFreeSlots: free)
            if let problem = probe.problem { return .failure(CLIUsageError(message: CLIMapRuleText.problem(problem))) }
            return .success(.mapRules(.add(server: server, maps: maps, minPlayers: players, minFreeSlots: free), json: json))
        }
    }
}

enum CLIMapRuleText {
    static func problem(_ problem: MapRule.Problem) -> String {
        switch problem {
        case .noMaps: return "--maps needs at least one map"
        case .tooManyPatterns: return "at most \(MapRule.maxPatterns) maps per rule"
        case .invalidPattern(let pattern): return "not a valid map name: \(pattern) (a name or a trailing *)"
        case .numbers: return "players 0-64, free slots 0-4"
        }
    }
}

extension CLIRunner {
    static func mapRules(_ command: MapRulesCommand, json: Bool, context: CLIContext) -> CLIResult {
        let store = MapRuleStore(fileURL: context.mapRulesURL)
        var rules = store.load()
        let snapshot = SnapshotStore(fileURL: context.snapshotURL).load().snapshot
        func label(_ rule: MapRule) -> String {
            switch rule.scope {
            case .allWatched: return "all watched servers"
            case .server(let id): return snapshot?.servers.first { $0.id == id }.map { "\($0.host):\($0.port)" } ?? id.uuidString
            }
        }
        func object(_ rule: MapRule) -> [String: Any] {
            var value: [String: Any] = ["id": rule.id.uuidString, "maps": rule.maps, "enabled": rule.enabled]
            switch rule.scope {
            case .allWatched: value["scope"] = "allWatched"
            case .server(let id):
                value["scope"] = "server"
                value["serverID"] = id.uuidString
                value["server"] = label(rule)
                if let entry = snapshot?.servers.first(where: { $0.id == id }) { value["watched"] = entry.watch }
            }
            if let minPlayers = rule.minPlayers { value["minPlayers"] = minPlayers }
            if let minFreeSlots = rule.minFreeSlots { value["minFreeSlots"] = minFreeSlots }
            return value
        }
        switch command {
        case .list:
            if json {
                return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "maprules",
                                                                      "rules": rules.map(object)]), stderr: "")
            }
            guard !rules.isEmpty else { return CLIResult(exitCode: 0, stdout: "No map rules.\n", stderr: "") }
            let lines = rules.map { "\($0.id.uuidString)  \(label($0))  \($0.maps.joined(separator: ","))"
                + ($0.minPlayers.map { "  >= \($0) players" } ?? "") + ($0.minFreeSlots.map { "  >= \($0) free slots" } ?? "")
                + ($0.enabled ? "" : "  (off)") }
            return CLIResult(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n", stderr: "")
        case .add(let server, let maps, let minPlayers, let minFreeSlots):
            let scope: MapRule.Scope
            var watched: Bool?
            if let server {
                let normalized = HostValidator.normalized(server.host)
                guard let entry = snapshot?.servers.first(where: { HostValidator.normalized($0.host) == normalized && $0.port == server.port }) else {
                    return failure("notFound", "server not in your list: \(server.host):\(server.port)", command: "maprules", json: json)
                }
                scope = .server(entry.id)
                watched = entry.watch
            } else {
                scope = .allWatched
            }
            guard rules.count < MapRule.maxRules else {
                return failure("limit", "at most \(MapRule.maxRules) map rules", command: "maprules", json: json, code: CLIExit.usage)
            }
            let rule = MapRule(scope: scope, maps: maps, minPlayers: minPlayers, minFreeSlots: minFreeSlots)
            rules.append(rule)
            do { try store.save(rules) } catch {
                return failure("writeFailed", "map-rules.json could not be written: \(error.localizedDescription)", command: "maprules", json: json)
            }
            if json {
                var out = object(rule)
                out["schemaVersion"] = CLIContext.jsonSchemaVersion
                out["command"] = "maprules"
                if watched == false { out["warning"] = "notWatched" }
                return CLIResult(exitCode: 0, stdout: CLIJSON.string(out), stderr: "")
            }
            var text = "Added \(rule.id.uuidString)\n"
            if watched == false { text += "Note: this server is not watched; rules only run on watched servers.\n" }
            return CLIResult(exitCode: 0, stdout: text, stderr: "")
        case .remove(let id):
            let matches = rules.filter { $0.id.uuidString.lowercased() == id.lowercased()
                || (id.count >= 8 && $0.id.uuidString.lowercased().hasPrefix(id.lowercased())) }
            guard matches.count == 1, let rule = matches.first else {
                return failure(matches.isEmpty ? "notFound" : "ambiguous", matches.isEmpty ? "no such rule: \(id)" : "more than one rule starts with \(id)",
                               command: "maprules", json: json)
            }
            rules.removeAll { $0.id == rule.id }
            do { try store.save(rules) } catch {
                return failure("writeFailed", "map-rules.json could not be written: \(error.localizedDescription)", command: "maprules", json: json)
            }
            if json {
                return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "maprules",
                                                                      "removed": rule.id.uuidString]), stderr: "")
            }
            return CLIResult(exitCode: 0, stdout: "Removed \(rule.id.uuidString)\n", stderr: "")
        }
    }
}
