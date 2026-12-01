import Foundation

// §86.8 `playeridentityctl quality <host[:port]> [--duration 15|30|60] [--no-icmp] [--json]`.
// Exit codes: 0 good, 10 fair, 11 poor, 3 not measurable (the server never answered); 1 usage; 2 the host could not be
// resolved. The result is appended to `quality.jsonl` and the history like the app does; no identity is read.

extension CLIRunner {
    static func quality(host: String, port: Int, duration: Int, includeICMP: Bool, json: Bool,
                        context: CLIContext) async -> CLIResult {
        let service = QualityTestService(resolver: context.resolver, gateway: context.qualityGateway,
                                         kinds: context.qualityKinds, interfaces: context.qualityInterfaces,
                                         runner: context.qualityRunner)
        let prepared = await service.prepare(host: host, port: port, durationSeconds: duration, includeICMP: includeICMP,
                                             serverID: nil)
        let request: QualityTestRequest
        switch prepared {
        case .success(let value): request = value
        case .failure(.invalidHost):
            return failure("invalidHost", "invalid host: \(host)", command: "quality", json: json, code: CLIExit.usage)
        case .failure(.unresolved):
            return failure("notFound", "host not found: \(host)", command: "quality", json: json)
        }
        guard case .completed(let result) = await service.run(request) else {
            return failure("cancelled", "the test was cancelled", command: "quality", json: json)
        }
        let record = result.record
        var writeError: String?
        do {
            try QualityStore(fileURL: context.paths.qualityFile).append(record, now: context.now())
            let line = HistoryEntry(ts: record.ts, kind: .qualityTest, host: "\(host):\(port)", new: record.verdict.rawValue,
                                    note: "loss \(QualityRecord.format(record.layers.a2s.lossPct))% (\(duration) s)")
            try HistoryStore(fileURL: context.paths.historyFile).append([line])
        } catch {
            writeError = error.localizedDescription
        }
        let verdict = record.verdict
        if json {
            var object: [String: Any] = [
                "schemaVersion": CLIContext.jsonSchemaVersion, "command": "quality", "host": host, "port": port,
                "durationSec": record.durationSec, "interface": record.iface, "verdict": verdict.rawValue,
                "hint": record.hint?.rawValue ?? NSNull(), "ts": iso(record.ts),
                "layers": ["gateway": layerJSON(record.layers.gateway, vpn: request.gateway == .vpn),
                           "icmp": layerJSON(record.layers.icmp, vpn: false), "a2s": layerJSON(record.layers.a2s, vpn: false)],
            ]
            if let writeError { object["writeError"] = writeError }
            return CLIResult(exitCode: verdict.exitCode, stdout: CLIJSON.string(object), stderr: "")
        }
        return CLIResult(exitCode: verdict.exitCode,
                         stdout: CLIQualityText.report(record, label: "\(host):\(port)", vpn: request.gateway == .vpn),
                         stderr: writeError.map { "playeridentityctl: the result could not be saved: \($0)\n" } ?? "")
    }

    private static func layerJSON(_ stats: LayerStats?, vpn: Bool) -> Any {
        guard let stats else { return vpn ? ["measured": false, "reason": "vpn"] as [String: Any] : NSNull() }
        func number(_ value: Double?) -> Any { value.map { (($0 * 10).rounded() / 10) as Any } ?? NSNull() }
        return ["measured": true, "sent": stats.sent, "recv": stats.recv, "late": stats.late, "lossPct": number(stats.lossPct),
                "min": number(stats.min), "avg": number(stats.avg), "median": number(stats.median), "p95": number(stats.p95),
                "max": number(stats.max), "jitter": number(stats.jitter), "spikes": stats.spikes,
                "noReply": stats.noReply] as [String: Any]
    }
}

/// The CLI has no resource bundle, so its texts are English and written here (§34).
enum CLIQualityText {
    static func verdict(_ value: QualityVerdict) -> String {
        switch value {
        case .good: return "Good"
        case .fair: return "Fair"
        case .poor: return "Poor"
        case .unmeasurable: return "Could not be measured"
        }
    }

    static func hint(_ value: QualityHint, wifi: Bool) -> String {
        switch value {
        case .localNetwork:
            return "The problem is most likely in your local network (Wi-Fi/modem)." + (wifi ? " Try a cable or move closer to the router." : "")
        case .path: return "The problem is in the internet path (provider or the server's network). A route test gives details."
        case .server: return "Your network is clean; the server answers slowly or limits queries. The in-game experience may differ."
        case .clean: return "Your connection is clean for this server."
        }
    }

    private static func line(_ stats: LayerStats?, title: String, silent: String, missing: String) -> String {
        guard let stats else { return "\(title): \(missing)" }
        if stats.noReply { return "\(title): \(silent)" }
        func ms(_ value: Double?) -> String { value.map { "\(QualityRecord.format($0)) ms" } ?? "—" }
        return "\(title): \(QualityRecord.format(stats.lossPct))% loss · median \(ms(stats.median)) · p95 \(ms(stats.p95))"
            + " · jitter \(stats.jitter.map { "\(QualityRecord.format($0)) ms" } ?? "could not be measured")"
            + (stats.late > 0 ? " · \(stats.late) late" : "")
    }

    static func report(_ record: QualityRecord, label: String, vpn: Bool) -> String {
        var lines = ["Connection quality — \(label)",
                     "\(verdict(record.verdict)) · \(record.iface) · \(record.durationSec) s",
                     line(record.layers.gateway, title: "Local network", silent: "no reply",
                          missing: vpn ? "VPN tunnel — local network not measured" : "not measured"),
                     line(record.layers.icmp, title: "Path (ICMP)", silent: "no reply — common, not a problem", missing: "not measured"),
                     line(record.layers.a2s, title: "Server (A2S)", silent: "the server does not respond", missing: "not measured")]
        if let value = record.hint { lines.append(hint(value, wifi: record.interfaceKind == .wifi)) }
        return lines.joined(separator: "\n") + "\n"
    }
}
