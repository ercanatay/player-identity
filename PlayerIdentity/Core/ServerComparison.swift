import Foundation

// MARK: - §88 server comparison

enum CompareRange: String, CaseIterable, Sendable, Equatable {
    case day, week

    var seconds: TimeInterval { self == .day ? 24 * 3600 : 7 * 24 * 3600 }

    var title: String { self == .day ? L10n.text(.compareRangeDay) : L10n.text(.compareRangeWeek) }
}

enum CompareMode: String, CaseIterable, Sendable, Equatable {
    case history, live

    var title: String { self == .history ? L10n.text(.compareModeHistory) : L10n.text(.compareModeLive) }
}

/// One server of the comparison, as the window shows it. `name` never carries an address (see `CompareNaming`).
struct CompareServerInput: Sendable, Equatable {
    var id: UUID
    var name: String
    var banned = false
    var unreachable = false
}

/// §88.5 why a server is not in the recommendation.
enum CompareExclusion: Sendable, Equatable {
    case banned, unreachable, insufficient

    var note: String {
        switch self {
        case .banned: return L10n.text(.compareExcludedBanned)
        case .unreachable: return L10n.text(.compareExcludedUnreachable)
        case .insufficient: return L10n.text(.compareInsufficient)
        }
    }
}

struct CompareColumn: Sendable, Equatable, Identifiable {
    var id: UUID
    var name: String
    /// Metric samples in the range (history) or probes sent (live).
    var sampleCount: Int
    /// §88.3 fewer than 10 samples: the column reads "not enough data".
    var insufficient: Bool
    var medianPing: Double?
    var p95Ping: Double?
    var onlineRatio: Double?
    var averagePlayers: Double?
    var busiestHour: Int?
    var lossPct: Double?
    var jitter: Double?
    var verdict: QualityVerdict?
    var verdictDate: Date?
    var score: Double?
    var exclusion: CompareExclusion?
    /// Ping over time for the line chart (history: the range's samples; live: the probes).
    var pingSeries: [ComparePoint]
}

struct ComparePoint: Sendable, Equatable {
    var time: Double
    var ping: Double
}

enum CompareRecommendation: Sendable, Equatable {
    /// Nothing can be recommended (no server with enough data that is not banned or unreachable).
    case none
    case server(id: UUID, name: String)
    /// The two best scores are within ±5.
    case noDifference
}

struct CompareHeatRow: Sendable, Equatable, Identifiable {
    var id: UUID
    var name: String
    /// Average players per hour of the day (0…23); `nil` = no sample in that hour.
    var hours: [Double?]
    var sampleCount: Int
    /// §88.4 fewer than 50 samples in 7 days: the row is gray.
    var isGray: Bool
}

struct ComparisonResult: Sendable, Equatable {
    var mode: CompareMode
    var range: CompareRange
    var columns: [CompareColumn]
    var recommendation: CompareRecommendation
    var heat: [CompareHeatRow]
}

/// §88.6 names for the window, the PNG and the CSV never carry an address: a label that is (or contains) the host, or
/// any IP literal, becomes "Server N".
enum CompareNaming {
    static func displayName(label: String, host: String, index: Int) -> String {
        let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = L10n.format(.compareServerN, String(index + 1))
        guard !text.isEmpty else { return fallback }
        let host = host.trimmingCharacters(in: .whitespaces).lowercased()
        if !host.isEmpty, text.lowercased().contains(host) { return fallback }
        for token in text.split(whereSeparator: { " ,;()[]<>\"'".contains($0) }) {
            var part = String(token)
            if let colon = part.lastIndex(of: ":"), part.filter({ $0 == ":" }).count == 1 { part = String(part[..<colon]) }
            if part.contains(".") || part.contains(":"), ServerAddress.parse(part) != nil { return fallback }
        }
        return text
    }
}

enum ComparisonMath {
    static let minSamples = 10
    static let heatmapMinSamples = 50
    static let scoreTie = 5.0
    static let onlineFloor = 0.95

    /// §88.5 `p95 + 20 × loss % + (online < 95 % ? 50 : 0)`; `nil` without a p95. A loss that was never measured adds 0
    /// (it is shown as "—", not invented).
    static func score(p95: Double?, lossPct: Double?, onlineRatio: Double?) -> Double? {
        guard let p95 else { return nil }
        return p95 + 20 * (lossPct ?? 0) + ((onlineRatio ?? 1) < onlineFloor ? 50 : 0)
    }

    /// §88.5 banned / unreachable servers are never recommended; within ±5 of the best there is no clear winner.
    static func recommend(_ columns: [CompareColumn]) -> CompareRecommendation {
        let eligible = columns.filter { $0.exclusion == nil && $0.score != nil }.sorted { $0.score! < $1.score! }
        guard let best = eligible.first else { return .none }
        if eligible.count >= 2, eligible[1].score! - best.score! <= scoreTie { return .noDifference }
        return .server(id: best.id, name: best.name)
    }

    // MARK: History

    static func history(servers: [CompareServerInput], metrics: [MetricSample], quality: [QualityRecord], range: CompareRange,
                        now: Date, calendar: Calendar = .current) -> ComparisonResult {
        let rangeStart = now.addingTimeInterval(-range.seconds)
        let weekStart = now.addingTimeInterval(-CompareRange.week.seconds)
        var columns: [CompareColumn] = []
        var heat: [CompareHeatRow] = []
        for server in servers {
            let all = metrics.filter { $0.serverID == server.id }
            let inRange = all.filter { $0.ts >= rangeStart && $0.ts <= now }
            let pings = inRange.compactMap { $0.online ? $0.ping.map(Double.init) : nil }.sorted()
            let players = inRange.compactMap { $0.players.map(Double.init) }
            let ownQuality = quality.filter { $0.serverID == server.id }
            let inRangeQuality = ownQuality.filter { $0.ts >= rangeStart && $0.ts <= now }
            let losses = inRangeQuality.map(\.layers.a2s.lossPct)
            let last = ownQuality.max { $0.ts < $1.ts }
            let insufficient = inRange.count < minSamples
            let online = inRange.isEmpty ? nil : Double(inRange.filter(\.online).count) / Double(inRange.count)
            let p95 = QualityMath.percentile(pings, 0.95)
            var column = CompareColumn(
                id: server.id, name: server.name, sampleCount: inRange.count, insufficient: insufficient,
                medianPing: QualityMath.median(pings), p95Ping: p95, onlineRatio: online,
                averagePlayers: players.isEmpty ? nil : players.reduce(0, +) / Double(players.count),
                busiestHour: busiestHour(inRange, calendar: calendar),
                lossPct: losses.isEmpty ? nil : losses.reduce(0, +) / Double(losses.count), jitter: nil,
                verdict: last?.verdict, verdictDate: last?.ts, score: nil, exclusion: nil,
                pingSeries: inRange.sorted { $0.ts < $1.ts }.compactMap { sample in
                    guard sample.online, let ping = sample.ping else { return nil }
                    return ComparePoint(time: sample.ts.timeIntervalSince(rangeStart), ping: Double(ping))
                })
            if insufficient {
                column.medianPing = nil; column.p95Ping = nil; column.onlineRatio = nil; column.averagePlayers = nil
                column.busiestHour = nil; column.lossPct = nil; column.pingSeries = []
            } else {
                column.score = score(p95: p95, lossPct: column.lossPct, onlineRatio: online)
            }
            column.exclusion = exclusion(server, insufficient: insufficient)
            columns.append(column)
            heat.append(heatRow(server, week: all.filter { $0.ts >= weekStart && $0.ts <= now }, calendar: calendar))
        }
        return ComparisonResult(mode: .history, range: range, columns: columns, recommendation: recommend(columns), heat: heat)
    }

    // MARK: Live

    /// The live values are the §86.4 numbers of the A2S layer of each server's newest live record.
    static func live(servers: [CompareServerInput], records: [UUID: QualityRecord], series: [UUID: [ComparePoint]] = [:],
                     metrics: [MetricSample], range: CompareRange, now: Date, calendar: Calendar = .current) -> ComparisonResult {
        let weekStart = now.addingTimeInterval(-CompareRange.week.seconds)
        var columns: [CompareColumn] = []
        var heat: [CompareHeatRow] = []
        for server in servers {
            let a2s = records[server.id]?.layers.a2s
            let answered = a2s.map { !$0.noReply && $0.recv > 0 } ?? false
            var column = CompareColumn(
                id: server.id, name: server.name, sampleCount: a2s?.sent ?? 0, insufficient: !answered,
                medianPing: answered ? a2s?.median : nil, p95Ping: answered ? a2s?.p95 : nil,
                onlineRatio: a2s.map { $0.sent == 0 ? 0 : Double($0.recv) / Double($0.sent) },
                averagePlayers: nil, busiestHour: nil, lossPct: a2s?.lossPct, jitter: answered ? a2s?.jitter : nil,
                verdict: records[server.id]?.verdict, verdictDate: records[server.id]?.ts, score: nil, exclusion: nil, pingSeries: answered ? (series[server.id] ?? []) : [])
            if answered { column.score = score(p95: column.p95Ping, lossPct: column.lossPct, onlineRatio: column.onlineRatio) }
            column.exclusion = exclusion(server, insufficient: !answered)
            columns.append(column)
            let week = metrics.filter { $0.serverID == server.id && $0.ts >= weekStart && $0.ts <= now }
            heat.append(heatRow(server, week: week, calendar: calendar))
        }
        return ComparisonResult(mode: .live, range: range, columns: columns, recommendation: recommend(columns), heat: heat)
    }

    // MARK: Pieces

    private static func exclusion(_ server: CompareServerInput, insufficient: Bool) -> CompareExclusion? {
        if server.banned { return .banned }
        if server.unreachable { return .unreachable }
        return insufficient ? .insufficient : nil
    }

    /// The hour of the day (local time) with the highest average player count.
    static func busiestHour(_ samples: [MetricSample], calendar: Calendar) -> Int? {
        let hours = hourlyAverages(samples, calendar: calendar)
        var best: (hour: Int, value: Double)?
        for (hour, value) in hours.enumerated() {
            guard let value else { continue }
            if best == nil || value > best!.value { best = (hour, value) }
        }
        return best?.hour
    }

    static func hourlyAverages(_ samples: [MetricSample], calendar: Calendar) -> [Double?] {
        var sums = [Double](repeating: 0, count: 24)
        var counts = [Int](repeating: 0, count: 24)
        for sample in samples {
            guard let players = sample.players else { continue }
            let hour = calendar.component(.hour, from: sample.ts)
            sums[hour] += Double(players)
            counts[hour] += 1
        }
        return (0..<24).map { counts[$0] == 0 ? nil : sums[$0] / Double(counts[$0]) }
    }

    private static func heatRow(_ server: CompareServerInput, week: [MetricSample], calendar: Calendar) -> CompareHeatRow {
        CompareHeatRow(id: server.id, name: server.name, hours: hourlyAverages(week, calendar: calendar),
                       sampleCount: week.count, isGray: week.count < heatmapMinSamples)
    }

    /// §88.5 a banned server is any whose current ban check says so; when no check is known the newest diagnosis decides.
    static func exclusionState(banStatus: BanStatus?, lastDiagnosis: DiagnosisVerdict?) -> (banned: Bool, unreachable: Bool) {
        let bannedStatuses: Set<BanStatus> = [.ipBanned, .cidBanned, .goldSrcBanned]
        let bannedVerdicts: Set<DiagnosisVerdict> = [.ipBanned, .cidBanned, .rangeBanned, .goldSrcBanned]
        if let banStatus, banStatus != .unknown {
            // A fresh check decides, except a range ban only the diagnosis can see.
            return (bannedStatuses.contains(banStatus) || (lastDiagnosis == .rangeBanned && banStatus == .ipBanned),
                    banStatus == .unreachable)
        }
        return (lastDiagnosis.map(bannedVerdicts.contains) ?? false, false)
    }
}

// MARK: - §88.6 export

enum ComparisonExport {
    /// One row per server; numbers with `.` decimals, ISO 8601 dates, no addresses.
    static func csv(_ result: ComparisonResult) -> String {
        let header = ["server", "mode", "range", "samples", "median_ping_ms", "p95_ping_ms", "online_pct", "avg_players",
                      "busiest_hour", "loss_pct", "jitter_ms", "last_quality", "last_quality_date", "score", "note"]
        let iso = ISO8601DateFormatter()
        func num(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "" }
        var lines = [header.joined(separator: ",")]
        for column in result.columns {
            let fields: [String] = [
                column.name, result.mode.rawValue, result.range.rawValue, String(column.sampleCount), num(column.medianPing),
                num(column.p95Ping), num(column.onlineRatio.map { $0 * 100 }), num(column.averagePlayers),
                column.busiestHour.map(String.init) ?? "", num(column.lossPct), num(column.jitter),
                column.verdict?.rawValue ?? "", column.verdictDate.map(iso.string(from:)) ?? "", num(column.score),
                column.exclusion.map { exclusionCode($0) } ?? "",
            ]
            lines.append(fields.map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func exclusionCode(_ exclusion: CompareExclusion) -> String {
        switch exclusion {
        case .banned: return "banned"
        case .unreachable: return "unreachable"
        case .insufficient: return "insufficient_data"
        }
    }

    /// RFC 4180 quoting; a leading `=`, `+`, `-` or `@` is neutralised so a spreadsheet never runs a label as a formula.
    static func escape(_ field: String) -> String {
        var text = field
        if let first = text.first, "=+-@".contains(first) { text = "'" + text }
        guard text.contains(where: { ",\"\r\n".contains($0) }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func recommendationText(_ recommendation: CompareRecommendation) -> String {
        switch recommendation {
        case .none: return L10n.text(.compareRecommendNone)
        case .noDifference: return L10n.text(.compareNoDifference)
        case .server(_, let name): return L10n.format(.compareRecommend, name)
        }
    }
}
