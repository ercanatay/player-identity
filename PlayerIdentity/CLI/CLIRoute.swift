import Foundation

// §87.6 `playeridentityctl route <host[:port]> [--rounds 1..5] [--asn] [--json]`.
// Exit codes: 0 no problem found, 12 a persistent loss or a delay jump, 3 traceroute could not be run; 1 usage; 2 the
// host could not be resolved. The result is appended to `routes.jsonl` and the history like the app does.

extension CLIRunner {
    static func route(host: String, rounds: Int, asn: Bool, json: Bool, context: CLIContext) async -> CLIResult {
        guard let address = await ServerAddressResolution.resolve(host: host, resolver: context.resolver) else {
            if HostValidator.classify(host) == nil {
                return failure("invalidHost", "invalid host: \(host)", command: "route", json: json, code: CLIExit.usage)
            }
            return failure("notFound", "host not found: \(host)", command: "route", json: json)
        }
        let request = RouteTestRequest(host: host, address: address, rounds: rounds, showASN: asn, serverID: nil)
        let outcome = await context.routeRunner.run(request)
        guard case .completed(let result) = outcome else {
            return failure(outcome == .cancelled ? "cancelled" : "tracerouteFailed", "traceroute could not be run",
                           command: "route", json: json, code: 3)
        }
        let record = result.record
        var writeError: String?
        do {
            try RouteStore(fileURL: context.paths.routesFile).append(record, now: context.now())
            let line = HistoryEntry(ts: record.ts, kind: .routeTest, host: host, new: record.verdict.rawValue,
                                    note: "\(record.hops.count) hops, \(result.completedRounds) rounds")
            try HistoryStore(fileURL: context.paths.historyFile).append([line])
        } catch {
            writeError = error.localizedDescription
        }
        let analysis = result.analysis
        let exit = record.verdict.exitCode
        if json {
            func number(_ value: Double?) -> Any { value.map { (($0 * 10).rounded() / 10) as Any } ?? NSNull() }
            var object: [String: Any] = [
                "schemaVersion": CLIContext.jsonSchemaVersion, "command": "route", "host": host, "target": record.target,
                "rounds": record.rounds, "timeLimit": result.timeLimited, "destinationReached": analysis.destinationReached,
                "verdict": record.verdict.rawValue, "ts": iso(record.ts),
                "hint": CLIRouteText.hintCode(analysis.hint),
                "hops": record.hops.map { hop -> [String: Any] in
                    ["n": hop.n, "addr": hop.addr ?? NSNull(), "asn": hop.asn ?? NSNull(), "sent": hop.sent, "recv": hop.recv,
                     "lossPct": number(hop.lossPct), "min": number(hop.min), "median": number(hop.median),
                     "max": number(hop.max), "cls": hop.cls.rawValue,
                     "state": CLIRouteText.stateCode(analysis.states[hop.n] ?? .normal)]
                },
            ]
            if let writeError { object["writeError"] = writeError }
            return CLIResult(exitCode: exit, stdout: CLIJSON.string(object), stderr: "")
        }
        return CLIResult(exitCode: exit, stdout: CLIRouteText.report(result, label: host),
                         stderr: writeError.map { "playeridentityctl: the result could not be saved: \($0)\n" } ?? "")
    }
}

/// The CLI has no resource bundle: English texts (§34).
enum CLIRouteText {
    static func hintCode(_ hint: RouteHint) -> String {
        switch hint {
        case .loss(let hop): return "loss@\(hop)"
        case .jump(let hop, _): return "jump@\(hop)"
        case .ok: return "ok"
        }
    }

    static func stateCode(_ state: RouteHopState) -> String {
        switch state {
        case .normal: return "normal"
        case .rateLimited: return "rateLimited"
        case .unverified: return "unverified"
        case .loss: return "loss"
        case .jump: return "jump"
        }
    }

    static func diagnosis(_ analysis: RouteAnalysis) -> String {
        var text: String
        switch analysis.hint {
        case .loss(let hop): text = "Loss starts at stop \(hop) and continues to the target."
        case .jump(let hop, _): text = "Delay jumps at stop \(hop). Across oceans this can be normal."
        case .ok: text = "No clear problem on the route."
        }
        if analysis.pointsToLocalNetwork, analysis.hint != .ok { text += " This may be a problem of your local network or modem." }
        return text
    }

    static func report(_ result: RouteTestResult, label: String) -> String {
        func ms(_ value: Double?) -> String { value.map { QualityRecord.format($0) } ?? "—" }
        var lines = ["Route test — \(label)", "\(result.record.hops.count) stops · \(result.completedRounds) rounds · "
                     + (result.analysis.destinationReached ? "the target answered" : "the target did not answer"),
                     diagnosis(result.analysis)]
        if result.analysis.destinationSilent {
            lines.append("The target did not answer — common for game servers; if the earlier stops are fine, it is not a problem.")
        }
        if result.timeLimited { lines.append("Time limit reached (120 s); the result uses the rounds finished so far.") }
        for hop in result.record.hops {
            let state = result.analysis.states[hop.n] ?? .normal
            var line = "\(hop.n)  \(hop.addr ?? "*")" + (hop.asn.map { " (\($0))" } ?? "")
                + "  \(QualityRecord.format(hop.lossPct))% loss · \(ms(hop.min)) / \(ms(hop.median)) / \(ms(hop.max)) ms · \(hop.cls.rawValue)"
            if state != .normal { line += " [\(stateCode(state))]" }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
