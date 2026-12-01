import Foundation

// MARK: - §94.6 owner panel numbers

enum OwnerText {
    /// `45 s` · `14 min` · `1 h 5 min` · `2 d 3 h`.
    static func duration(_ seconds: Int) -> String {
        let total = Swift.max(0, seconds)
        if total < 60 { return L10n.format(.ownerDurSeconds, String(total)) }
        let minutes = total / 60
        if minutes < 60 { return L10n.format(.ownerDurMinutes, String(minutes)) }
        let hours = minutes / 60
        if hours < 24 { return L10n.format(.ownerDurHoursMinutes, String(hours), String(minutes % 60)) }
        return L10n.format(.ownerDurDaysHours, String(hours / 24), String(hours % 24))
    }

    /// `2026-12-02 10:15 UTC`.
    static func utc(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date) + " UTC"
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        let text = String(format: "%.2f", value * 100)
        return (text.hasSuffix(".00") ? String(text.dropLast(3)) : text) + "%"
    }
}

enum OwnerAnalysis {
    static let day: TimeInterval = 24 * 60 * 60
    /// §94.6 the four uptime windows.
    static let windows: [(title: L10nKey, seconds: TimeInterval)] = [
        (.ownerPanelWindow24h, day), (.ownerPanelWindow7d, 7 * day), (.ownerPanelWindow30d, 30 * day), (.ownerPanelWindow90d, 90 * day)
    ]

    struct UptimeResult: Equatable {
        var okSamples = 0
        var samples = 0
        /// Share of the window's 5-minute slots that have a measurement (0…1): "no measurement" stretches lower it.
        var coverage = 0.0
        /// `okSamples / samples`; `nil` without any measurement.
        var percent: Double? { samples > 0 ? Double(okSamples) / Double(samples) : nil }
    }

    /// Lines with the same server and 5-minute slot (a partial bucket written when the app quit or the Mac slept, then the
    /// rest) are one slot: counts add up, the averages are weighted, the maps add up. Oldest first.
    static func merged(_ list: [OwnerSummary]) -> [OwnerSummary] {
        struct Key: Hashable { var id: UUID; var ts: Date }
        var order: [Key] = []
        var table: [Key: OwnerSummary] = [:]
        for item in list {
            let key = Key(id: item.serverID, ts: item.ts)
            guard var current = table[key] else {
                order.append(key)
                table[key] = item
                continue
            }
            let okA = Double(current.okSamples)
            let okB = Double(item.okSamples)
            func weighted(_ a: Double?, _ b: Double?) -> Double? {
                switch (a, b) {
                case (let a?, let b?): return okA + okB > 0 ? (a * okA + b * okB) / (okA + okB) : a
                case (let a?, nil): return a
                case (nil, let b?): return b
                case (nil, nil): return nil
                }
            }
            current.pingAvg = weighted(current.pingAvg, item.pingAvg)
            current.playersAvg = weighted(current.playersAvg, item.playersAvg)
            current.pingMin = [current.pingMin, item.pingMin].compactMap { $0 }.min()
            current.pingMax = [current.pingMax, item.pingMax].compactMap { $0 }.max()
            current.playersMax = [current.playersMax, item.playersMax].compactMap { $0 }.max()
            current.samples += item.samples
            current.okSamples += item.okSamples
            for (map, count) in item.maps { current.maps[map, default: 0] += count }
            table[key] = current
        }
        return order.compactMap { table[$0] }.sorted { ($0.ts, $0.serverID.uuidString) < ($1.ts, $1.serverID.uuidString) }
    }

    private static func inWindow(_ merged: [OwnerSummary], serverID: UUID, now: Date, window: TimeInterval) -> [OwnerSummary] {
        let start = now.addingTimeInterval(-window)
        return merged.filter { $0.serverID == serverID && $0.ts >= start && $0.ts <= now }
    }

    /// §94.6 uptime = successful / all measurements of the window; "no measurement" is not in it, and the coverage says how
    /// much of the window was measured.
    static func uptime(_ merged: [OwnerSummary], serverID: UUID, now: Date, window: TimeInterval) -> UptimeResult {
        let list = inWindow(merged, serverID: serverID, now: now, window: window)
        var result = UptimeResult()
        for item in list {
            result.okSamples += item.okSamples
            result.samples += item.samples
        }
        let slots = Swift.max(1, window / OwnerSummary.bucketSeconds)
        result.coverage = Swift.min(1, Double(list.filter { $0.samples > 0 }.count) / slots)
        return result
    }

    /// Outages that touch the window, newest first.
    static func incidents(_ all: [OwnerIncident], serverID: UUID, now: Date, window: TimeInterval) -> [OwnerIncident] {
        let start = now.addingTimeInterval(-window)
        return all.filter { $0.serverID == serverID && $0.start <= now && ($0.end ?? now) >= start }.sorted { $0.start > $1.start }
    }

    /// Weekday (Monday first) × hour: the average number of players; `nil` where nothing was measured.
    static func heatmap(_ merged: [OwnerSummary], serverID: UUID, now: Date, window: TimeInterval = 90 * day,
                        calendar: Calendar = .current) -> [[Double?]] {
        var sums = [[Double]](repeating: [Double](repeating: 0, count: 24), count: 7)
        var weights = [[Double]](repeating: [Double](repeating: 0, count: 24), count: 7)
        for item in inWindow(merged, serverID: serverID, now: now, window: window) {
            guard let average = item.playersAvg, item.okSamples > 0 else { continue }
            let parts = calendar.dateComponents([.weekday, .hour], from: item.ts)
            guard let weekday = parts.weekday, let hour = parts.hour else { continue }
            let row = (weekday + 5) % 7                     // 1 = Sunday → 6, 2 = Monday → 0
            sums[row][hour] += average * Double(item.okSamples)
            weights[row][hour] += Double(item.okSamples)
        }
        return (0..<7).map { row in (0..<24).map { hour in weights[row][hour] > 0 ? sums[row][hour] / weights[row][hour] : nil } }
    }

    /// The most players seen at once in the window, and when.
    static func peak(_ merged: [OwnerSummary], serverID: UUID, now: Date, window: TimeInterval) -> (players: Int, at: Date)? {
        inWindow(merged, serverID: serverID, now: now, window: window)
            .compactMap { item in item.playersMax.map { ($0, item.ts) } }
            .max { $0.0 < $1.0 }
            .map { (players: $0.0, at: $0.1) }
    }

    /// Share of the measured time per map (0…1), largest first.
    static func mapShare(_ merged: [OwnerSummary], serverID: UUID, now: Date, window: TimeInterval) -> [(map: String, share: Double)] {
        var counts: [String: Int] = [:]
        for item in inWindow(merged, serverID: serverID, now: now, window: window) {
            for (map, count) in item.maps { counts[map, default: 0] += count }
        }
        let total = Double(counts.values.reduce(0, +))
        guard total > 0 else { return [] }
        return counts.map { (map: $0.key, share: Double($0.value) / total) }
            .sorted { ($0.share, $1.map) > ($1.share, $0.map) }
    }
}

// MARK: - §94.7 export and the status page

struct OwnerServerInfo: Sendable, Equatable {
    var label: String
    var host: String
    var port: Int

    var address: String { ServerAddressText.hostPort(host: host, port: port) }
}

/// What the public status page shows: a name, optionally `host:port`, the last state, 30 / 90 day uptime, the last ten
/// outages and the players of the last day. No player address, CID or identity of the person who made the page.
struct OwnerStatusData: Sendable, Equatable {
    enum State: String, Sendable, Equatable { case up, down, unknown }

    struct Point: Codable, Sendable, Equatable {
        var ts: Date
        var playersAvg: Double?
        var playersMax: Int?
    }

    var name: String
    var address: String?
    var state: State
    var lastCheck: Date?
    var uptime30: Double?
    var uptime90: Double?
    var incidents: [OwnerIncident]
    var players: [Point]
    var generatedAt: Date
}

enum OwnerExport {
    static let statusIncidentLimit = 10
    static let csvColumns = ["ts", "serverID", "samples", "okSamples", "pingMin", "pingAvg", "pingMax", "playersAvg", "playersMax", "maps"]

    static func statusData(server: OwnerServerInfo, summaries: [OwnerSummary], incidents: [OwnerIncident], serverID: UUID,
                           now: Date, hideAddress: Bool) -> OwnerStatusData {
        let merged = OwnerAnalysis.merged(summaries)
        let own = merged.filter { $0.serverID == serverID }
        let list = incidents.filter { $0.serverID == serverID }
        let newest = own.last
        let state: OwnerStatusData.State
        if list.contains(where: \.isOpen) {
            state = .down
        } else if let newest, now.timeIntervalSince(newest.ts) < 30 * 60, newest.okSamples > 0 {
            state = .up
        } else {
            state = .unknown
        }
        let day = OwnerAnalysis.day
        let points = own.filter { $0.ts >= now.addingTimeInterval(-day) && $0.ts <= now }
            .map { OwnerStatusData.Point(ts: $0.ts, playersAvg: $0.playersAvg, playersMax: $0.playersMax) }
        return OwnerStatusData(
            name: server.label.isEmpty ? server.host : server.label,
            address: hideAddress ? nil : server.address,
            state: state,
            lastCheck: newest.map { $0.ts.addingTimeInterval(OwnerSummary.bucketSeconds) }.map { Swift.min($0, now) },
            uptime30: OwnerAnalysis.uptime(merged, serverID: serverID, now: now, window: 30 * day).percent,
            uptime90: OwnerAnalysis.uptime(merged, serverID: serverID, now: now, window: 90 * day).percent,
            incidents: Array(list.sorted { $0.start > $1.start }.prefix(statusIncidentLimit)),
            players: points,
            generatedAt: now)
    }

    /// CSV (RFC 4180) of the 5-minute summaries.
    static func csv(_ summaries: [OwnerSummary]) -> String {
        let formatter = ISO8601DateFormatter()
        func number(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "" }
        var rows: [[String]] = []
        for item in OwnerAnalysis.merged(summaries) {
            let maps: String = item.maps.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ";")
            var row: [String] = [formatter.string(from: item.ts), item.serverID.uuidString, String(item.samples), String(item.okSamples)]
            row.append(item.pingMin.map { String($0) } ?? "")
            row.append(number(item.pingAvg))
            row.append(item.pingMax.map { String($0) } ?? "")
            row.append(number(item.playersAvg))
            row.append(item.playersMax.map { String($0) } ?? "")
            row.append(maps)
            rows.append(row)
        }
        return CSV.encode([csvColumns] + rows)
    }

    private struct Document: Encodable {
        struct Server: Encodable { var label: String; var host: String; var port: Int }
        struct Window: Encodable { var window: String; var uptime: Double?; var coverage: Double; var samples: Int }
        var schemaVersion = 1
        var generatedAt: Date
        var server: Server
        var uptime: [Window]
        var incidents: [OwnerIncident]
        var gaps: [OwnerGap]
        var summaries: [OwnerSummary]
    }

    /// Full JSON export: the server, uptime per window, outages, no-measurement stretches and the summaries.
    static func json(server: OwnerServerInfo, serverID: UUID, summaries: [OwnerSummary], incidents: [OwnerIncident],
                     gaps: [OwnerGap], now: Date) -> String {
        let merged = OwnerAnalysis.merged(summaries)
        let names = ["24h", "7d", "30d", "90d"]
        let windows = zip(names, OwnerAnalysis.windows).map { name, window -> Document.Window in
            let result = OwnerAnalysis.uptime(merged, serverID: serverID, now: now, window: window.seconds)
            return Document.Window(window: name, uptime: result.percent, coverage: result.coverage, samples: result.samples)
        }
        let document = Document(generatedAt: now, server: .init(label: server.label, host: server.host, port: server.port), uptime: windows,
                                incidents: incidents.filter { $0.serverID == serverID }.sorted { $0.start < $1.start },
                                gaps: gaps.filter { $0.serverID == serverID }.sorted { $0.start < $1.start },
                                summaries: merged.filter { $0.serverID == serverID })
        guard let data = try? HistoryCoding.makeEncoder(pretty: true).encode(document) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private struct StatusDocument: Encodable {
        struct Incident: Encodable { var start: Date; var end: Date?; var durationSec: Int?; var lastMap: String? }
        var schemaVersion = 1
        var generatedAt: Date
        var name: String
        var address: String?
        var status: String
        var lastCheck: Date?
        var uptime30: Double?
        var uptime90: Double?
        var incidents: [Incident]
        var players: [OwnerStatusData.Point]
    }

    /// `status.json` of the status page.
    static func statusJSON(_ page: OwnerStatusData) -> String {
        let document = StatusDocument(generatedAt: page.generatedAt, name: page.name, address: page.address, status: page.state.rawValue,
                                      lastCheck: page.lastCheck, uptime30: page.uptime30, uptime90: page.uptime90,
                                      incidents: page.incidents.map { .init(start: $0.start, end: $0.end, durationSec: $0.durationSec, lastMap: $0.lastMap) },
                                      players: page.players)
        guard let data = try? HistoryCoding.makeEncoder(pretty: true).encode(document) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static let contentSecurityPolicy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:"

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// `status.html`: one self-contained file. Inline CSS and an inline SVG chart; no script, font, image or other request
    /// of any kind, and a Content-Security-Policy that forbids them.
    static func statusHTML(_ page: OwnerStatusData, language: String = "en") -> String {
        let stateText: String
        let stateColor: String
        switch page.state {
        case .up: (stateText, stateColor) = (L10n.text(.ownerPageStatusUp), "#1a7f37")
        case .down: (stateText, stateColor) = (L10n.text(.ownerPageStatusDown), "#cf222e")
        case .unknown: (stateText, stateColor) = (L10n.text(.ownerPageStatusUnknown), "#6e7781")
        }
        let none = L10n.text(.ownerPageNoData)
        var rows = ""
        for incident in page.incidents {
            let duration = incident.durationSec.map(OwnerText.duration) ?? L10n.text(.ownerPanelOngoing)
            rows += "<tr><td>\(escape(OwnerText.utc(incident.start)))</td><td>\(escape(duration))</td><td>\(escape(incident.lastMap ?? "—"))</td></tr>\n"
        }
        let incidentBlock = page.incidents.isEmpty
            ? "<p>\(escape(L10n.text(.ownerPageNone)))</p>"
            : """
              <table><thead><tr><th>\(escape(L10n.text(.ownerPageColumnStart)))</th><th>\(escape(L10n.text(.ownerPageColumnDuration)))</th><th>\(escape(L10n.text(.ownerPageColumnMap)))</th></tr></thead>
              <tbody>
              \(rows)</tbody></table>
              """
        return """
        <!DOCTYPE html>
        <html lang="\(escape(language))">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(page.name))</title>
        <style>
        body{font-family:-apple-system,"Helvetica Neue",Arial,sans-serif;margin:0;background:#f6f8fa;color:#1f2328}
        main{max-width:720px;margin:0 auto;padding:24px 16px}
        h1{font-size:24px;margin:0 0 4px}
        .addr{color:#59636e;font-family:ui-monospace,Menlo,monospace;margin:0 0 16px}
        .badge{display:inline-block;padding:4px 12px;border-radius:12px;color:#fff;font-weight:600}
        .card{background:#fff;border:1px solid #d1d9e0;border-radius:8px;padding:16px;margin:16px 0}
        .grid{display:flex;gap:16px;flex-wrap:wrap}.grid div{flex:1;min-width:140px}
        .big{font-size:28px;font-weight:700}
        h2{font-size:16px;margin:0 0 8px}
        table{width:100%;border-collapse:collapse}th,td{text-align:left;padding:6px 4px;border-bottom:1px solid #eaeef2;font-size:14px}
        .muted{color:#59636e;font-size:12px}
        </style>
        </head>
        <body>
        <main>
        <h1>\(escape(page.name))</h1>
        \(page.address.map { "<p class=\"addr\">\(escape($0))</p>" } ?? "")
        <p><span class="badge" style="background:\(stateColor)">\(escape(stateText))</span>
        <span class="muted">\(escape(L10n.text(.ownerPageLastCheck))): \(escape(page.lastCheck.map(OwnerText.utc) ?? none))</span></p>
        <div class="card grid">
        <div><div class="muted">\(escape(L10n.text(.ownerPageUptime30)))</div><div class="big">\(escape(OwnerText.percent(page.uptime30)))</div></div>
        <div><div class="muted">\(escape(L10n.text(.ownerPageUptime90)))</div><div class="big">\(escape(OwnerText.percent(page.uptime90)))</div></div>
        </div>
        <div class="card"><h2>\(escape(L10n.text(.ownerPageIncidents)))</h2>
        \(incidentBlock)
        </div>
        <div class="card"><h2>\(escape(L10n.text(.ownerPagePlayers)))</h2>
        \(chart(page, none: none))
        </div>
        <p class="muted">\(escape(L10n.format(.ownerPageGenerated, OwnerText.utc(page.generatedAt))))</p>
        </main>
        </body>
        </html>
        """
    }

    /// Players of the last 24 hours as an inline SVG line (no xmlns needed in HTML, so no URL appears in the file).
    private static func chart(_ page: OwnerStatusData, none: String) -> String {
        let points = page.players.filter { $0.playersAvg != nil }
        guard points.count >= 2 else { return "<p class=\"muted\">\(escape(none))</p>" }
        let width = 640.0, height = 120.0
        let start = page.generatedAt.addingTimeInterval(-OwnerAnalysis.day).timeIntervalSince1970
        let top = Swift.max(1, points.compactMap(\.playersMax).max() ?? 1, Int((points.compactMap(\.playersAvg).max() ?? 1).rounded(.up)))
        let line = points.map { point -> String in
            let x = (point.ts.timeIntervalSince1970 - start) / OwnerAnalysis.day * width
            let y = height - (point.playersAvg ?? 0) / Double(top) * (height - 8) - 4
            return String(format: "%.1f,%.1f", Swift.min(Swift.max(x, 0), width), y)
        }.joined(separator: " ")
        return """
        <svg viewBox="0 0 \(Int(width)) \(Int(height))" width="100%" role="img" aria-label="\(escape(L10n.text(.ownerPagePlayers)))"><rect width="\(Int(width))" height="\(Int(height))" fill="#f6f8fa"/><polyline fill="none" stroke="#0969da" stroke-width="2" points="\(line)"/></svg>
        <p class="muted">max \(top)</p>
        """
    }
}

enum OwnerExportFormat: String, Sendable, CaseIterable { case csv, json, html }

enum OwnerExportError: Error, Sendable, Equatable {
    case unknownServer
    case write(String)
}

extension OwnerExport {
    /// §94.7 writes `status.html` and `status.json`. A destination ending in `.html` is the page itself (the JSON goes next to
    /// it as `status.json`); anything else is a folder.
    static func writeStatusPage(_ page: OwnerStatusData, to destination: URL, language: String = "en") -> Result<[URL], OwnerExportError> {
        let isFile = destination.pathExtension.lowercased() == "html"
        let folder = isFile ? destination.deletingLastPathComponent() : destination
        let htmlURL = isFile ? destination : folder.appendingPathComponent("status.html", isDirectory: false)
        let jsonURL = folder.appendingPathComponent("status.json", isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(statusHTML(page, language: language).utf8).write(to: htmlURL, options: .atomic)
            try Data(statusJSON(page).utf8).write(to: jsonURL, options: .atomic)
            return .success([htmlURL, jsonURL])
        } catch {
            return .failure(.write(error.localizedDescription))
        }
    }
}
