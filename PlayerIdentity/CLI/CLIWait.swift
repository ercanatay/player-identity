import Foundation

// §89.6 `playeridentityctl wait <host[:port]> [--slots 1..4] [--timeout 15m|30m|1h|2h] [--interval 5..30] [--count-bots]
// [--json]`: blocks. Exit codes: 0 a slot is free, 3 the time is up, 4 the server did not answer (3 queries in a row,
// then five minutes); 1 usage; 2 the host could not be resolved. The CLI never starts the game.

extension CLIRunner {
    static func wait(host: String, port: Int, settings: SlotWaitSettings, json: Bool, context: CLIContext) async -> CLIResult {
        guard HostValidator.classify(host) != nil else {
            return failure("invalidHost", "invalid host: \(host)", command: "wait", json: json, code: CLIExit.usage)
        }
        guard await ServerAddressResolution.resolve(host: host, resolver: context.resolver) != nil else {
            return failure("notFound", "host not found: \(host)", command: "wait", json: json)
        }
        let query = context.slotWaitQuery ?? UDPSlotWaitQuery(transport: context.udpTransport, resolver: context.resolver)
        var wait = SlotWait(serverID: UUID(), label: host, host: host, port: port, settings: settings, startedAt: context.now())
        var reason: SlotWaitEndReason?
        var opened = false
        while reason == nil, !opened {
            if let expired = wait.expiry(at: context.now()) { reason = expired; break }
            let observation = await query.query(host: host, port: port)
            for event in wait.observe(observation, at: context.now()) {
                switch event {
                case .opened: opened = true
                case .ended(let ended): reason = ended
                case .refilled, .silent: break
                }
            }
            if reason == nil, !opened { await context.waitSleep(TimeInterval(settings.interval)) }
        }
        let code: Int32
        let outcome: String
        if opened {
            code = 0; outcome = "free"
        } else if reason == .noResponse {
            code = 4; outcome = "noResponse"
        } else {
            code = 3; outcome = "timeout"
        }
        let players = wait.players.map(String.init) ?? "?"
        let maxPlayers = wait.maxPlayers.map(String.init) ?? "?"
        if json {
            var object: [String: Any] = ["schemaVersion": CLIContext.jsonSchemaVersion, "command": "wait", "host": host, "port": port,
                                         "outcome": outcome, "slots": settings.slots, "countBots": settings.countBots]
            if let value = wait.players { object["players"] = value }
            if let value = wait.maxPlayers { object["maxPlayers"] = value }
            if let value = wait.map { object["map"] = value }
            return CLIResult(exitCode: code, stdout: CLIJSON.string(object), stderr: "")
        }
        let text: String
        switch outcome {
        case "free": text = "A slot opened on \(host):\(port) (\(players)/\(maxPlayers))" + (wait.map.map { " — map \($0)" } ?? "")
        case "noResponse": text = "The server is not responding: \(host):\(port)"
        default: text = "Time is up: no slot opened on \(host):\(port)"
        }
        return CLIResult(exitCode: code, stdout: text + "\n", stderr: "")
    }
}
