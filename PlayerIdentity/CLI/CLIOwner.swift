import Foundation

// §94.8 `playeridentityctl owner status | incidents [--days N] | export --format csv|json|html --out <path>`
// Reads the owner files next to profile.json (written by the app while it monitors in the menu bar mode) and the servers
// marked "My server". It never queries a server. Exit 0 ok, 1 usage error, 2 write error, 3 nothing marked / not found.

enum OwnerCLICommand: Equatable, Sendable {
    case status(server: String?)
    case incidents(server: String?, days: Int)
    case export(server: String?, format: OwnerExportFormat, out: String, hideAddress: Bool)
}

extension CLIParser {
    static func parseOwner(_ rest: [String], options: [String: String], flags: Set<String>, json: Bool) -> Result<CLICommand, CLIUsageError> {
        guard let sub = rest.first else { return .failure(CLIUsageError(message: "owner needs status, incidents or export")) }
        guard rest.count == 1 else { return .failure(CLIUsageError(message: "owner \(sub) takes no arguments")) }
        var allowed: Set<String> = ["--server"]
        switch sub {
        case "status": break
        case "incidents": allowed.insert("--days")
        case "export": allowed.formUnion(["--format", "--out"])
        default: return .failure(CLIUsageError(message: "owner needs status, incidents or export"))
        }
        if let bad = options.keys.first(where: { !allowed.contains($0) }) {
            return .failure(CLIUsageError(message: "\(bad) is not valid for owner \(sub)"))
        }
        if flags.contains("--hide-address"), sub != "export" {
            return .failure(CLIUsageError(message: "--hide-address is only valid for owner export"))
        }
        let server = options["--server"]
        if let server, server.trimmingCharacters(in: .whitespaces).isEmpty { return .failure(CLIUsageError(message: "--server needs a value")) }
        switch sub {
        case "status":
            return .success(.owner(.status(server: server), json: json))
        case "incidents":
            var days = 30
            if let text = options["--days"] {
                guard let value = Int(text), (1...365).contains(value) else { return .failure(CLIUsageError(message: "--days must be 1 to 365")) }
                days = value
            }
            return .success(.owner(.incidents(server: server, days: days), json: json))
        default:
            guard let formatText = options["--format"], let format = OwnerExportFormat(rawValue: formatText) else {
                return .failure(CLIUsageError(message: "owner export needs --format csv, json or html"))
            }
            guard let out = options["--out"], !out.trimmingCharacters(in: .whitespaces).isEmpty else {
                return .failure(CLIUsageError(message: "owner export needs --out <path>"))
            }
            if json { return .failure(CLIUsageError(message: "--json is not valid for owner export")) }
            return .success(.owner(.export(server: server, format: format, out: out, hideAddress: flags.contains("--hide-address")), json: false))
        }
    }
}

extension CLIRunner {
    static func owner(_ command: OwnerCLICommand, json: Bool, context: CLIContext) async -> CLIResult {
        guard let snapshot = SnapshotStore(fileURL: context.snapshotURL).load().snapshot else {
            return failure("notFound", "there is no saved record", command: "owner", json: json, code: 3)
        }
        let serverText: String?
        switch command {
        case .status(let server), .incidents(let server, _), .export(let server, _, _, _): serverText = server
        }
        let owners = snapshot.servers.filter(\.owner)
        guard !owners.isEmpty else {
            return failure("notFound", "no server is marked \"My server\" (mark one in the app: edit the server)", command: "owner", json: json, code: 3)
        }
        var chosen = owners
        if let serverText {
            guard let entry = match(serverText, in: snapshot.servers) else {
                return failure("notFound", "no such server: \(serverText)", command: "owner", json: json, code: 3)
            }
            guard entry.owner else {
                return failure("notFound", "\(serverText) is not marked \"My server\"", command: "owner", json: json, code: 3)
            }
            chosen = [entry]
        }
        let store = OwnerStore(directory: context.snapshotURL.deletingLastPathComponent())
        let now = context.now()
        return await withEnglishOwner(context) {
            switch command {
            case .status: return status(chosen, store: store, now: now, json: json)
            case .incidents(_, let days): return incidents(chosen, store: store, now: now, days: days, json: json)
            case .export(_, let format, let out, let hide): return export(chosen, store: store, now: now, format: format, out: out, hideAddress: hide)
            }
        }
    }

    private static func match(_ text: String, in servers: [ServerEntry]) -> ServerEntry? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if CLIServerTarget.isIndex(value), let number = Int(value) { return (1...max(servers.count, 1)).contains(number) && number <= servers.count ? servers[number - 1] : nil }
        guard let target = CLIHostPort.parse(value) else { return nil }
        return servers.first { HostValidator.normalized($0.host) == HostValidator.normalized(target.host) && $0.port == target.port }
    }

    private static func withEnglishOwner<T>(_ context: CLIContext, _ body: () -> T) async -> T {
        guard let bundle = context.englishBundle else { return body() }
        return L10n.$bundle.withValue(bundle) { body() }
    }

    private static func name(_ entry: ServerEntry) -> String { entry.label.isEmpty ? entry.host : entry.label }
    private static func address(_ entry: ServerEntry) -> String { ServerAddressText.hostPort(host: entry.host, port: entry.port) }

    private static func status(_ servers: [ServerEntry], store: OwnerStore, now: Date, json: Bool) -> CLIResult {
        let summaries = OwnerAnalysis.merged(store.summaries.load())
        let incidents = store.incidents.load()
        let names = ["24h", "7d", "30d", "90d"]
        var lines: [String] = []
        var objects: [[String: Any]] = []
        for entry in servers {
            let page = OwnerExport.statusData(server: OwnerServerInfo(label: entry.label, host: entry.host, port: entry.port), summaries: summaries,
                                              incidents: incidents, serverID: entry.id, now: now, hideAddress: false)
            let results = OwnerAnalysis.windows.map { OwnerAnalysis.uptime(summaries, serverID: entry.id, now: now, window: $0.seconds) }
            let parts = zip(names, results).map { "\($0) \(OwnerText.percent($1.percent))" }.joined(separator: " · ")
            lines.append("\(name(entry)) (\(address(entry))) — \(page.state.rawValue) · \(parts) · measured \(OwnerText.percent(results[2].coverage)) of 30 d")
            var uptime: [String: Any] = [:]
            for (windowName, result) in zip(names, results) {
                uptime[windowName] = ["uptime": result.percent as Any? ?? NSNull(), "coverage": result.coverage, "samples": result.samples]
            }
            objects.append(["label": entry.label, "address": address(entry), "state": page.state.rawValue, "uptime": uptime,
                            "openIncident": incidents.contains { $0.serverID == entry.id && $0.isOpen }])
        }
        if json { return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "owner", "servers": objects]), stderr: "") }
        return CLIResult(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n", stderr: "")
    }

    private static func incidents(_ servers: [ServerEntry], store: OwnerStore, now: Date, days: Int, json: Bool) -> CLIResult {
        let all = store.incidents.load()
        var lines: [String] = []
        var objects: [[String: Any]] = []
        for entry in servers {
            let list = OwnerAnalysis.incidents(all, serverID: entry.id, now: now, window: TimeInterval(days) * OwnerAnalysis.day)
            for incident in list {
                let duration = incident.durationSec.map(OwnerText.duration) ?? "ongoing"
                lines.append("\(name(entry))  \(OwnerText.utc(incident.start))  \(duration)  last map \(incident.lastMap ?? "-")")
                objects.append(["server": name(entry), "start": ISO8601DateFormatter().string(from: incident.start),
                                "end": incident.end.map { ISO8601DateFormatter().string(from: $0) } as Any? ?? NSNull(),
                                "durationSec": incident.durationSec as Any? ?? NSNull(), "lastMap": incident.lastMap as Any? ?? NSNull()])
            }
        }
        if json { return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "owner", "days": days, "incidents": objects]), stderr: "") }
        return CLIResult(exitCode: 0, stdout: lines.isEmpty ? "No outages in the last \(days) days.\n" : lines.joined(separator: "\n") + "\n", stderr: "")
    }

    private static func export(_ servers: [ServerEntry], store: OwnerStore, now: Date, format: OwnerExportFormat, out: String, hideAddress: Bool) -> CLIResult {
        guard servers.count == 1, let entry = servers.first else {
            return CLIResult(exitCode: CLIExit.usage, stdout: "", stderr: "playeridentityctl: several servers are marked; pick one with --server\n")
        }
        let info = OwnerServerInfo(label: entry.label, host: entry.host, port: entry.port)
        let summaries = store.summaries.load().filter { $0.serverID == entry.id }
        let incidents = store.incidents.load()
        let destination = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
        switch format {
        case .html:
            let page = OwnerExport.statusData(server: info, summaries: summaries, incidents: incidents, serverID: entry.id, now: now, hideAddress: hideAddress)
            switch OwnerExport.writeStatusPage(page, to: destination) {
            case .success(let urls): return CLIResult(exitCode: 0, stdout: urls.map { "Wrote \($0.path)" }.joined(separator: "\n") + "\n", stderr: "")
            case .failure(let error): return writeFailure(error)
            }
        case .csv, .json:
            let text = format == .csv ? OwnerExport.csv(summaries)
                : OwnerExport.json(server: info, serverID: entry.id, summaries: summaries, incidents: incidents, gaps: store.gaps.load(), now: now)
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: destination, options: .atomic)
                return CLIResult(exitCode: 0, stdout: "Wrote \(destination.path)\n", stderr: "")
            } catch {
                return writeFailure(.write(error.localizedDescription))
            }
        }
    }

    private static func writeFailure(_ error: OwnerExportError) -> CLIResult {
        if case .write(let reason) = error { return CLIResult(exitCode: CLIExit.network, stdout: "", stderr: "playeridentityctl: the file could not be written: \(reason)\n") }
        return CLIResult(exitCode: CLIExit.network, stdout: "", stderr: "playeridentityctl: the file could not be written\n")
    }
}
